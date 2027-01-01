use std::collections::{HashMap, VecDeque};
use std::net::SocketAddr;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use axum::Json;
use axum::body::{Bytes, to_bytes};
use axum::extract::{ConnectInfo, Request, State};
use axum::http::header::{ACCEPT, CONTENT_TYPE};
use axum::http::{HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use newsly_db::{
    BetaInviteConfigRecord, BetaInviteMode, BetaInviteStatus, load_beta_invite_config,
    record_beta_invite_request,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::AppState;
use crate::config::validate_testflight_public_url;
use crate::public_pages::{LandingFormState, render_landing_response};

const MAX_EMAIL_BYTES: usize = 254;
const MAX_LOCAL_PART_BYTES: usize = 64;
const MAX_BODY_BYTES: usize = 4_096;
const RATE_LIMIT_WINDOW: Duration = Duration::from_secs(600);
const RATE_LIMIT_MAX_REQUESTS: usize = 10;
const RATE_LIMIT_MAX_KEYS: usize = 10_000;

const INVALID_EMAIL_MESSAGE: &str = "Enter an email address like name@example.com.";
const RATE_LIMITED_MESSAGE: &str = "Too many attempts right now. Try again in a few minutes.";
const SERVER_ERROR_MESSAGE: &str = "We couldn't check your invite just now. Try again in a minute.";

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum EffectiveInvitePolicy {
    Waitlist,
    Open { testflight_url: String },
}

impl EffectiveInvitePolicy {
    /// Resolves the live invite admission policy, failing closed to `Waitlist` whenever `Open`
    /// has no valid `https://testflight.apple.com/...` URL configured.
    #[must_use]
    pub(crate) fn resolve(
        stored: &BetaInviteConfigRecord,
        default_mode: BetaInviteMode,
        env_testflight_url: Option<&str>,
    ) -> Self {
        let mode = stored.mode_override.unwrap_or(default_mode);
        let url = stored
            .testflight_url_override
            .as_deref()
            .and_then(validate_testflight_public_url)
            .or_else(|| env_testflight_url.and_then(validate_testflight_public_url));

        match (mode, url) {
            (BetaInviteMode::Open, Some(testflight_url)) => Self::Open { testflight_url },
            _ => Self::Waitlist,
        }
    }
}

#[derive(Debug)]
pub(crate) struct InviteRateLimiter {
    window: Duration,
    max_requests: usize,
    max_keys: usize,
    buckets: Mutex<HashMap<String, VecDeque<Instant>>>,
}

impl InviteRateLimiter {
    #[must_use]
    pub(crate) fn new() -> Self {
        Self::with_limits(
            RATE_LIMIT_WINDOW,
            RATE_LIMIT_MAX_REQUESTS,
            RATE_LIMIT_MAX_KEYS,
        )
    }

    #[must_use]
    fn with_limits(window: Duration, max_requests: usize, max_keys: usize) -> Self {
        Self {
            window,
            max_requests,
            max_keys,
            buckets: Mutex::new(HashMap::new()),
        }
    }

    pub(crate) fn allow(&self, key: &str, now: Instant) -> bool {
        let mut buckets = self
            .buckets
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let cutoff = now.checked_sub(self.window);

        if buckets.len() >= self.max_keys && !buckets.contains_key(key) {
            buckets.retain(|_, timestamps| {
                while let Some(front) = timestamps.front() {
                    if cutoff.is_some_and(|limit| *front < limit) {
                        timestamps.pop_front();
                    } else {
                        break;
                    }
                }
                !timestamps.is_empty()
            });
            if buckets.len() >= self.max_keys
                && let Some(oldest_key) = buckets
                    .iter()
                    .min_by_key(|(_, timestamps)| timestamps.back().copied())
                    .map(|(entry_key, _)| entry_key.clone())
            {
                buckets.remove(&oldest_key);
            }
        }

        let timestamps = buckets.entry(key.to_owned()).or_default();
        while let Some(front) = timestamps.front() {
            if cutoff.is_some_and(|limit| *front < limit) {
                timestamps.pop_front();
            } else {
                break;
            }
        }
        if timestamps.len() >= self.max_requests {
            return false;
        }
        timestamps.push_back(now);
        true
    }
}

#[derive(Debug, Deserialize)]
struct InviteSubmissionPayload {
    #[serde(default)]
    email: String,
    #[serde(default)]
    website: String,
}

#[derive(Debug, Serialize)]
#[serde(tag = "status", rename_all = "snake_case")]
enum InviteJsonResponse {
    Waitlisted,
    Admitted { testflight_url: String },
}

#[derive(Debug, Serialize)]
struct InviteJsonError {
    error: &'static str,
}

pub(super) async fn submit_invite(State(state): State<AppState>, request: Request) -> Response {
    let headers = request.headers().clone();
    let peer = request
        .extensions()
        .get::<ConnectInfo<SocketAddr>>()
        .map(|info| info.0);
    let wants_json = accepts_json(&headers);
    let Ok(body) = to_bytes(request.into_body(), MAX_BODY_BYTES).await else {
        return error_response(
            wants_json,
            StatusCode::PAYLOAD_TOO_LARGE,
            "",
            SERVER_ERROR_MESSAGE,
        );
    };

    let Some(payload) = parse_submission_payload(&headers, &body) else {
        return error_response(
            wants_json,
            StatusCode::UNPROCESSABLE_ENTITY,
            "",
            INVALID_EMAIL_MESSAGE,
        );
    };

    // Silently accept honeypot bot submissions without touching PostgreSQL or revealing the link.
    if !payload.website.trim().is_empty() {
        return waitlisted_response(wants_json);
    }

    let ip_hash = client_ip_hash(&headers, peer);
    if !state.invite_rate_limiter.allow(&ip_hash, Instant::now()) {
        return error_response(
            wants_json,
            StatusCode::TOO_MANY_REQUESTS,
            payload.email.trim(),
            RATE_LIMITED_MESSAGE,
        );
    }

    let (email_raw, email_normalized) = match validate_and_normalize_email(&payload.email) {
        Ok(validated) => validated,
        Err(message) => {
            return invalid_email_response(wants_json, payload.email.trim(), message);
        }
    };

    let stored_config = match load_beta_invite_config(state.database.pool()).await {
        Ok(config) => config,
        Err(error) => {
            tracing::error!(error = %error, "failed to load beta invite config");
            return error_response(
                wants_json,
                StatusCode::INTERNAL_SERVER_ERROR,
                &email_raw,
                SERVER_ERROR_MESSAGE,
            );
        }
    };

    let policy = EffectiveInvitePolicy::resolve(
        &stored_config,
        state.beta_invite_default_mode,
        state.testflight_public_url.as_deref(),
    );
    let effective_status = match policy {
        EffectiveInvitePolicy::Open { .. } => BetaInviteStatus::Admitted,
        EffectiveInvitePolicy::Waitlist => BetaInviteStatus::Waitlisted,
    };

    if let Err(error) = record_beta_invite_request(
        state.database.pool(),
        &email_raw,
        &email_normalized,
        effective_status,
        Some(&ip_hash),
    )
    .await
    {
        tracing::error!(error = %error, "failed to persist beta invite request");
        return error_response(
            wants_json,
            StatusCode::INTERNAL_SERVER_ERROR,
            &email_raw,
            SERVER_ERROR_MESSAGE,
        );
    }

    match policy {
        EffectiveInvitePolicy::Open { testflight_url } => {
            admitted_response(wants_json, testflight_url)
        }
        EffectiveInvitePolicy::Waitlist => waitlisted_response(wants_json),
    }
}

fn accepts_json(headers: &HeaderMap) -> bool {
    headers
        .get(ACCEPT)
        .and_then(|value| value.to_str().ok())
        .is_some_and(|accept| accept.contains("application/json"))
}

fn parse_submission_payload(headers: &HeaderMap, body: &Bytes) -> Option<InviteSubmissionPayload> {
    let content_type = headers
        .get(CONTENT_TYPE)
        .and_then(|value| value.to_str().ok())
        .unwrap_or_default()
        .to_ascii_lowercase();

    if content_type.starts_with("application/json") {
        serde_json::from_slice(body).ok()
    } else {
        parse_form_urlencoded(body)
    }
}

fn parse_form_urlencoded(body: &Bytes) -> Option<InviteSubmissionPayload> {
    let text = std::str::from_utf8(body).ok()?;
    let mut email = String::new();
    let mut website = String::new();
    for pair in text.split('&').filter(|segment| !segment.is_empty()) {
        let (key, value) = pair.split_once('=').unwrap_or((pair, ""));
        let decoded_key = decode_form_component(key);
        let decoded_value = decode_form_component(value);
        match decoded_key.as_str() {
            "email" => email = decoded_value,
            "website" => website = decoded_value,
            _ => {}
        }
    }
    Some(InviteSubmissionPayload { email, website })
}

fn decode_form_component(raw: &str) -> String {
    let replaced = raw.replace('+', " ");
    percent_encoding::percent_decode_str(&replaced)
        .decode_utf8_lossy()
        .into_owned()
}

pub(crate) fn client_ip_hash(headers: &HeaderMap, peer: Option<SocketAddr>) -> String {
    let candidate = headers
        .get("cf-connecting-ip")
        .and_then(|value| value.to_str().ok())
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .or_else(|| {
            headers
                .get("x-forwarded-for")
                .and_then(|value| value.to_str().ok())
                .and_then(|value| value.split(',').next())
                .map(str::trim)
                .filter(|value| !value.is_empty())
        })
        .or_else(|| {
            headers
                .get("x-real-ip")
                .and_then(|value| value.to_str().ok())
                .map(str::trim)
                .filter(|value| !value.is_empty())
        })
        .map(str::to_owned)
        .or_else(|| peer.map(|addr| addr.ip().to_string()))
        .unwrap_or_else(|| "unknown".to_owned());

    let digest = Sha256::digest(candidate.as_bytes());
    let mut hex = String::with_capacity(32);
    for byte in &digest[..16] {
        use std::fmt::Write as _;
        let _ = write!(hex, "{byte:02x}");
    }
    hex
}

pub(crate) fn validate_and_normalize_email(raw: &str) -> Result<(String, String), &'static str> {
    let trimmed = raw.trim();
    if trimmed.is_empty()
        || trimmed.len() > MAX_EMAIL_BYTES
        || trimmed
            .chars()
            .any(|ch| ch.is_whitespace() || ch.is_control())
    {
        return Err(INVALID_EMAIL_MESSAGE);
    }
    let Some((local, domain)) = trimmed.split_once('@') else {
        return Err(INVALID_EMAIL_MESSAGE);
    };
    if local.is_empty()
        || local.len() > MAX_LOCAL_PART_BYTES
        || domain.is_empty()
        || domain.contains('@')
        || !domain.contains('.')
        || domain.starts_with('.')
        || domain.ends_with('.')
        || domain.contains("..")
    {
        return Err(INVALID_EMAIL_MESSAGE);
    }
    if domain.split('.').any(|label| {
        label.is_empty()
            || label.starts_with('-')
            || label.ends_with('-')
            || !label
                .chars()
                .all(|ch| ch.is_ascii_alphanumeric() || ch == '-')
    }) {
        return Err(INVALID_EMAIL_MESSAGE);
    }
    let tld = domain.rsplit('.').next().unwrap_or_default();
    if tld.len() < 2 {
        return Err(INVALID_EMAIL_MESSAGE);
    }
    Ok((trimmed.to_owned(), trimmed.to_ascii_lowercase()))
}

fn admitted_response(wants_json: bool, testflight_url: String) -> Response {
    if wants_json {
        return (
            StatusCode::OK,
            Json(InviteJsonResponse::Admitted { testflight_url }),
        )
            .into_response();
    }
    render_landing_response(
        StatusCode::OK,
        &LandingFormState::Admitted { testflight_url },
    )
}

fn waitlisted_response(wants_json: bool) -> Response {
    if wants_json {
        return (StatusCode::OK, Json(InviteJsonResponse::Waitlisted)).into_response();
    }
    render_landing_response(StatusCode::OK, &LandingFormState::Waitlisted)
}

fn invalid_email_response(wants_json: bool, email: &str, message: &'static str) -> Response {
    if wants_json {
        return (
            StatusCode::UNPROCESSABLE_ENTITY,
            Json(InviteJsonError { error: message }),
        )
            .into_response();
    }
    render_landing_response(
        StatusCode::UNPROCESSABLE_ENTITY,
        &LandingFormState::Invalid {
            email: email.to_owned(),
            message,
        },
    )
}

fn error_response(
    wants_json: bool,
    status: StatusCode,
    email: &str,
    message: &'static str,
) -> Response {
    if wants_json {
        return (status, Json(InviteJsonError { error: message })).into_response();
    }
    render_landing_response(
        status,
        &LandingFormState::Error {
            email: email.to_owned(),
            message,
        },
    )
}

#[cfg(test)]
mod tests {
    use std::time::{Duration, Instant};

    use chrono::Utc;
    use newsly_db::{BetaInviteConfigRecord, BetaInviteMode};

    use super::{EffectiveInvitePolicy, InviteRateLimiter, validate_and_normalize_email};

    #[test]
    fn email_validation_accepts_normal_and_rejects_malformed_or_oversized() {
        assert_eq!(
            validate_and_normalize_email("  Willem.Ave+beta@Example.COM "),
            Ok((
                "Willem.Ave+beta@Example.COM".to_owned(),
                "willem.ave+beta@example.com".to_owned()
            ))
        );
        assert!(validate_and_normalize_email("").is_err());
        assert!(validate_and_normalize_email("willem@gmail").is_err());
        assert!(validate_and_normalize_email("a@@b.com").is_err());
        assert!(validate_and_normalize_email("a@.example.com").is_err());
        assert!(validate_and_normalize_email("a@example.c").is_err());
        assert!(validate_and_normalize_email("a b@example.com").is_err());

        let too_long = format!("{}@example.com", "a".repeat(250));
        assert!(validate_and_normalize_email(&too_long).is_err());
    }

    #[test]
    fn effective_policy_fails_closed_when_open_has_no_valid_testflight_url() {
        let base = BetaInviteConfigRecord {
            mode_override: None,
            testflight_url_override: None,
            updated_at: Utc::now(),
        };

        assert_eq!(
            EffectiveInvitePolicy::resolve(&base, BetaInviteMode::Waitlist, None),
            EffectiveInvitePolicy::Waitlist
        );
        assert_eq!(
            EffectiveInvitePolicy::resolve(&base, BetaInviteMode::Open, None),
            EffectiveInvitePolicy::Waitlist
        );
        assert_eq!(
            EffectiveInvitePolicy::resolve(
                &base,
                BetaInviteMode::Open,
                Some("https://example.com/not-testflight")
            ),
            EffectiveInvitePolicy::Waitlist
        );
        assert_eq!(
            EffectiveInvitePolicy::resolve(
                &base,
                BetaInviteMode::Open,
                Some("https://testflight.apple.com/join/AbCd1234")
            ),
            EffectiveInvitePolicy::Open {
                testflight_url: "https://testflight.apple.com/join/AbCd1234".to_owned()
            }
        );

        let db_waitlist_override = BetaInviteConfigRecord {
            mode_override: Some(BetaInviteMode::Waitlist),
            testflight_url_override: Some("https://testflight.apple.com/join/Override1".to_owned()),
            updated_at: Utc::now(),
        };
        assert_eq!(
            EffectiveInvitePolicy::resolve(
                &db_waitlist_override,
                BetaInviteMode::Open,
                Some("https://testflight.apple.com/join/EnvFallback")
            ),
            EffectiveInvitePolicy::Waitlist
        );

        let db_open_override = BetaInviteConfigRecord {
            mode_override: Some(BetaInviteMode::Open),
            testflight_url_override: Some("https://testflight.apple.com/join/Override1".to_owned()),
            updated_at: Utc::now(),
        };
        assert_eq!(
            EffectiveInvitePolicy::resolve(&db_open_override, BetaInviteMode::Waitlist, None),
            EffectiveInvitePolicy::Open {
                testflight_url: "https://testflight.apple.com/join/Override1".to_owned()
            }
        );
    }

    #[test]
    fn rate_limiter_enforces_window_and_bounds_key_capacity() {
        let limiter = InviteRateLimiter::with_limits(Duration::from_secs(60), 2, 2);
        let start = Instant::now();

        assert!(limiter.allow("ip-a", start));
        assert!(limiter.allow("ip-a", start + Duration::from_secs(1)));
        assert!(!limiter.allow("ip-a", start + Duration::from_secs(2)));
        assert!(limiter.allow("ip-a", start + Duration::from_secs(61)));

        assert!(limiter.allow("ip-b", start + Duration::from_secs(62)));
        assert!(limiter.allow("ip-c", start + Duration::from_secs(63)));
    }
}
