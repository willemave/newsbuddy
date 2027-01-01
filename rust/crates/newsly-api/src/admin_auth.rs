use std::collections::{HashMap, VecDeque};
use std::net::SocketAddr;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use axum::body::Body;
use axum::extract::rejection::JsonRejection;
use axum::extract::{ConnectInfo, State};
use axum::http::header::{
    CACHE_CONTROL, HOST, ORIGIN, REFERER, REFERRER_POLICY, RETRY_AFTER, SET_COOKIE,
    X_CONTENT_TYPE_OPTIONS,
};
use axum::http::{Extensions, HeaderMap, HeaderValue, Method, Request, StatusCode};
use axum::middleware::Next;
use axum::response::{Html, IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use chrono::Utc;
use newsly_contracts::{AdminLoginRequest, AdminLoginResponse};
use reqwest::Url;

use crate::error::ApiError;
use crate::gateway::RouteOwnershipStamp;
use crate::public_invites::client_ip_hash;
use crate::write_support::{decode_json, internal_error};
use crate::{AppState, request_id_from_headers};

const ADMIN_LOGIN_PAGE: &str = include_str!("../templates/admin_login.html");
const FREE_LOGIN_ATTEMPTS: u32 = 3;
const BASE_CLIENT_BACKOFF_SECS: u64 = 2;
const MAX_CLIENT_BACKOFF_SECS: u64 = 30;
const CLIENT_FAILURE_WINDOW: Duration = Duration::from_secs(15 * 60);
const GLOBAL_FAILURE_WINDOW: Duration = Duration::from_secs(5 * 60);
const GLOBAL_BURST_THRESHOLD: usize = 20;
const GLOBAL_PACING_DELAY: Duration = Duration::from_secs(2);
const MAX_TRACKED_CLIENTS: usize = 1_024;
const MAX_GLOBAL_FAILURES: usize = 256;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ThrottleScope {
    Client,
    Global,
}

impl ThrottleScope {
    const fn as_str(self) -> &'static str {
        match self {
            Self::Client => "client",
            Self::Global => "global",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ThrottleDecision {
    Allowed,
    Throttled {
        scope: ThrottleScope,
        retry_after_seconds: u64,
    },
}

#[derive(Debug, Clone, Copy)]
struct ClientFailureState {
    failures: u32,
    last_failure: Instant,
    blocked_until: Option<Instant>,
}

#[derive(Debug, Default)]
struct ThrottleState {
    clients: HashMap<String, ClientFailureState>,
    global_failures: VecDeque<Instant>,
    global_blocked_until: Option<Instant>,
}

/// Progressive slowdown for failed `/auth/admin/login` attempts.
///
/// Uses short bounded cooldowns (never a hard account lockout) so an attacker cannot lock out the
/// operator out of `/admin`, while still capping password guesses per IP and globally.
/// Production firewalld restricts ports 80/443 strictly to Cloudflare ranges, so
/// `CF-Connecting-IP` reflects the real client IP there; the global burst pacing bounds
/// distributed credential stuffing regardless of client IP.
#[derive(Debug)]
pub(crate) struct AdminLoginThrottle {
    state: Mutex<ThrottleState>,
}

impl AdminLoginThrottle {
    #[must_use]
    pub(crate) fn new() -> Self {
        Self {
            state: Mutex::new(ThrottleState::default()),
        }
    }

    fn check(&self, client_key: &str, now: Instant) -> ThrottleDecision {
        let mut state = self
            .state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        prune_global_failures(&mut state.global_failures, now);

        if let Some(entry) = state.clients.get(client_key) {
            if now.saturating_duration_since(entry.last_failure) <= CLIENT_FAILURE_WINDOW {
                if let Some(until) = entry.blocked_until
                    && until > now
                {
                    return ThrottleDecision::Throttled {
                        scope: ThrottleScope::Client,
                        retry_after_seconds: remaining_seconds(until, now),
                    };
                }
            } else {
                state.clients.remove(client_key);
            }
        }

        if let Some(until) = state.global_blocked_until
            && until > now
        {
            return ThrottleDecision::Throttled {
                scope: ThrottleScope::Global,
                retry_after_seconds: remaining_seconds(until, now),
            };
        }

        ThrottleDecision::Allowed
    }

    fn record_failure(&self, client_key: &str, now: Instant) -> (u32, u64) {
        let mut state = self
            .state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        prune_global_failures(&mut state.global_failures, now);
        if state.global_failures.len() >= MAX_GLOBAL_FAILURES {
            state.global_failures.pop_front();
        }
        state.global_failures.push_back(now);
        if state.global_failures.len() >= GLOBAL_BURST_THRESHOLD {
            state.global_blocked_until = Some(now + GLOBAL_PACING_DELAY);
        }

        if state.clients.len() >= MAX_TRACKED_CLIENTS && !state.clients.contains_key(client_key) {
            state.clients.retain(|_, entry| {
                now.saturating_duration_since(entry.last_failure) <= CLIENT_FAILURE_WINDOW
            });
            if state.clients.len() >= MAX_TRACKED_CLIENTS
                && let Some(oldest_key) = state
                    .clients
                    .iter()
                    .min_by_key(|(_, entry)| entry.last_failure)
                    .map(|(key, _)| key.clone())
            {
                state.clients.remove(&oldest_key);
            }
        }

        let entry = state
            .clients
            .entry(client_key.to_owned())
            .and_modify(|existing| {
                if now.saturating_duration_since(existing.last_failure) > CLIENT_FAILURE_WINDOW {
                    existing.failures = 0;
                    existing.blocked_until = None;
                }
            })
            .or_insert(ClientFailureState {
                failures: 0,
                last_failure: now,
                blocked_until: None,
            });
        entry.failures = entry.failures.saturating_add(1);
        entry.last_failure = now;

        if entry.failures >= FREE_LOGIN_ATTEMPTS {
            let shift = (entry.failures - FREE_LOGIN_ATTEMPTS).min(4);
            let delay_secs = (BASE_CLIENT_BACKOFF_SECS << shift).min(MAX_CLIENT_BACKOFF_SECS);
            entry.blocked_until = Some(now + Duration::from_secs(delay_secs));
            (entry.failures, delay_secs)
        } else {
            entry.blocked_until = None;
            (entry.failures, 0)
        }
    }

    fn record_success(&self, client_key: &str) {
        let mut state = self
            .state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        state.clients.remove(client_key);
    }
}

fn prune_global_failures(failures: &mut VecDeque<Instant>, now: Instant) {
    while let Some(front) = failures.front() {
        if now.saturating_duration_since(*front) > GLOBAL_FAILURE_WINDOW {
            failures.pop_front();
        } else {
            break;
        }
    }
}

fn remaining_seconds(until: Instant, now: Instant) -> u64 {
    let remaining = until.saturating_duration_since(now);
    let secs = remaining.as_secs();
    if remaining.subsec_nanos() > 0 {
        secs.saturating_add(1)
    } else {
        secs.max(1)
    }
}

pub(super) fn router() -> Router<AppState> {
    Router::new()
        .route("/auth/admin/login", get(login_page).post(login))
        .route("/auth/admin/logout", post(logout))
}

/// Rejects cross-origin and sibling-subdomain state-changing admin requests.
///
/// `SameSite=Lax` cookies block unrelated sites, but sibling subdomains on the same registrable
/// domain (`*.willemsavenue.com`) are still same-site. Checking `Sec-Fetch-Site`, `Origin`, and
/// `Referer` against the request's own host and scheme closes that gap across every admin route.
pub(super) async fn enforce_admin_origin(
    State(state): State<AppState>,
    request: Request<Body>,
    next: Next,
) -> Response {
    enforce_admin_origin_with_policy(state.secure_admin_cookie, request, next).await
}

async fn enforce_admin_origin_with_policy(
    require_https_and_origin: bool,
    request: Request<Body>,
    next: Next,
) -> Response {
    if matches!(
        *request.method(),
        Method::GET | Method::HEAD | Method::OPTIONS
    ) {
        return next.run(request).await;
    }

    let path = request.uri().path().to_owned();
    let headers = request.headers();
    if let Err(reason) = validate_admin_origin(headers, &path, require_https_and_origin) {
        let request_id = request_id_from_headers(headers);
        tracing::warn!(
            path = %path,
            request_id = %request_id,
            reason,
            "rejected admin state-changing request with invalid origin"
        );
        return ApiError::new(
            StatusCode::FORBIDDEN,
            "invalid_origin",
            "Cross-origin admin request rejected",
            request_id,
        )
        .into_response();
    }

    next.run(request).await
}

fn validate_admin_origin(
    headers: &HeaderMap,
    path: &str,
    require_https_and_origin: bool,
) -> Result<(), &'static str> {
    if let Some(fetch_site) = headers.get("sec-fetch-site") {
        let fetch_site = fetch_site
            .to_str()
            .map(str::trim)
            .map(str::to_ascii_lowercase)
            .map_err(|_| "invalid sec-fetch-site header")?;
        if fetch_site != "same-origin" && fetch_site != "none" {
            return Err("cross-origin sec-fetch-site");
        }
    }

    let expected = expected_request_origin(headers, require_https_and_origin)?;

    if let Some(origin) = headers.get(ORIGIN) {
        let origin = origin
            .to_str()
            .map(str::trim)
            .map_err(|_| "invalid origin header")?;
        if origin.is_empty() || origin.eq_ignore_ascii_case("null") {
            return Err("opaque null origin");
        }
        let parsed = parse_strict_origin(origin)?;
        if !same_origin(&parsed, &expected) {
            return Err("mismatched origin header");
        }
        return Ok(());
    }

    if let Some(referer) = headers.get(REFERER) {
        let referer = referer
            .to_str()
            .map(str::trim)
            .map_err(|_| "invalid referer header")?;
        let parsed = Url::parse(referer).map_err(|_| "malformed referer header")?;
        if !matches!(parsed.scheme(), "http" | "https") || !same_origin(&parsed, &expected) {
            return Err("mismatched referer header");
        }
        return Ok(());
    }

    // In production/staging, cookie-authenticated admin writes must present Origin or Referer.
    // `/auth/admin/login` stays callable from non-browser CLI/curl scripts when neither header is
    // present (any supplied Origin/Referer/Sec-Fetch-Site is still validated above).
    if require_https_and_origin && path != "/auth/admin/login" {
        return Err("missing origin and referer headers");
    }

    Ok(())
}

fn expected_request_origin(headers: &HeaderMap, require_https: bool) -> Result<Url, &'static str> {
    let host = headers
        .get(HOST)
        .and_then(|value| value.to_str().ok())
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .ok_or("missing host header")?;
    if host.contains('/') || host.contains('@') || host.contains('?') || host.contains('#') {
        return Err("malformed host header");
    }
    let forwarded_https = headers
        .get("x-forwarded-proto")
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.split(',').next())
        .map(str::trim)
        .is_some_and(|value| value.eq_ignore_ascii_case("https"));
    let scheme = if require_https || forwarded_https {
        "https"
    } else {
        "http"
    };
    let parsed = Url::parse(&format!("{scheme}://{host}")).map_err(|_| "malformed host header")?;
    if parsed.host_str().is_none() || parsed.path() != "/" {
        return Err("malformed host header");
    }
    Ok(parsed)
}

fn parse_strict_origin(raw: &str) -> Result<Url, &'static str> {
    if raw.ends_with('/') {
        return Err("malformed origin header");
    }
    let parsed = Url::parse(raw).map_err(|_| "malformed origin header")?;
    if !matches!(parsed.scheme(), "http" | "https")
        || !parsed.username().is_empty()
        || parsed.password().is_some()
        || parsed.host_str().is_none()
        || parsed.path() != "/"
        || parsed.query().is_some()
        || parsed.fragment().is_some()
    {
        return Err("malformed origin header");
    }
    Ok(parsed)
}

fn same_origin(left: &Url, right: &Url) -> bool {
    left.scheme().eq_ignore_ascii_case(right.scheme())
        && left.host_str().is_some_and(|left_host| {
            right
                .host_str()
                .is_some_and(|right_host| left_host.eq_ignore_ascii_case(right_host))
        })
        && left.port_or_known_default() == right.port_or_known_default()
}

#[utoipa::path(
    get,
    path = "/auth/admin/login",
    operation_id = "adminLoginPage",
    tag = "auth",
    responses(
        (status = 200, description = "Admin login page", content_type = "text/html", body = String),
        (status = 409, description = "Stale runtime owner", body = newsly_contracts::ErrorEnvelope)
    )
)]
pub(super) async fn login_page(
    _headers: HeaderMap,
    _stamp: RouteOwnershipStamp,
) -> Result<Response, ApiError> {
    let mut response = Html(format!(
        "{}{}",
        crate::admin_shell::admin_shell("Sign in", None),
        ADMIN_LOGIN_PAGE
    ))
    .into_response();
    response
        .headers_mut()
        .insert(CACHE_CONTROL, HeaderValue::from_static("no-store"));
    response
        .headers_mut()
        .insert(REFERRER_POLICY, HeaderValue::from_static("no-referrer"));
    response
        .headers_mut()
        .insert(X_CONTENT_TYPE_OPTIONS, HeaderValue::from_static("nosniff"));
    response.headers_mut().insert(
        "x-robots-tag",
        HeaderValue::from_static("noindex, nofollow, noarchive"),
    );
    Ok(response)
}

#[utoipa::path(
    post,
    path = "/auth/admin/login",
    operation_id = "adminLogin",
    tag = "auth",
    request_body = AdminLoginRequest,
    responses(
        (status = 200, description = "Admin session created", body = AdminLoginResponse),
        (status = 401, description = "Invalid admin password", body = newsly_contracts::ErrorEnvelope),
        (status = 403, description = "Invalid request origin", body = newsly_contracts::ErrorEnvelope),
        (status = 409, description = "Stale runtime owner", body = newsly_contracts::ErrorEnvelope),
        (status = 422, description = "Validation Error", body = newsly_contracts::ErrorEnvelope),
        (status = 429, description = "Too many sign-in attempts", body = newsly_contracts::ErrorEnvelope),
        (status = 500, description = "Internal server error", body = newsly_contracts::ErrorEnvelope)
    )
)]
pub(super) async fn login(
    State(state): State<AppState>,
    headers: HeaderMap,
    extensions: Extensions,
    _stamp: RouteOwnershipStamp,
    payload: Result<Json<AdminLoginRequest>, JsonRejection>,
) -> Result<Response, ApiError> {
    let request_id = request_id_from_headers(&headers);
    let peer = extensions
        .get::<ConnectInfo<SocketAddr>>()
        .map(|info| info.0);
    let client_key = client_ip_hash(&headers, peer);
    let now = Instant::now();

    if let ThrottleDecision::Throttled {
        scope,
        retry_after_seconds,
    } = state.admin_login_throttle.check(&client_key, now)
    {
        tracing::warn!(
            client_ip_hash = %client_key,
            request_id = %request_id,
            outcome = "throttled",
            throttle_scope = scope.as_str(),
            retry_after_seconds,
            "admin login attempt throttled"
        );
        let mut response = ApiError::new(
            StatusCode::TOO_MANY_REQUESTS,
            "rate_limit_exceeded",
            "Too many sign-in attempts. Wait a few seconds and try again.",
            request_id,
        )
        .into_response();
        if let Ok(value) = HeaderValue::from_str(&retry_after_seconds.to_string()) {
            response.headers_mut().insert(RETRY_AFTER, value);
        }
        return Ok(response);
    }

    let Json(payload) = decode_json(payload, &request_id)?;
    if !state.auth.verify_admin_password(&payload.password) {
        let (consecutive_failures, next_cooldown_seconds) = state
            .admin_login_throttle
            .record_failure(&client_key, Instant::now());
        tracing::warn!(
            client_ip_hash = %client_key,
            request_id = %request_id,
            outcome = "invalid_password",
            consecutive_failures,
            next_cooldown_seconds,
            "admin login attempt failed"
        );
        return Err(ApiError::new(
            StatusCode::UNAUTHORIZED,
            "authentication_required",
            "Invalid admin password",
            request_id,
        ));
    }

    state.admin_login_throttle.record_success(&client_key);
    tracing::info!(
        client_ip_hash = %client_key,
        request_id = %request_id,
        outcome = "succeeded",
        "admin login succeeded"
    );

    let token = state
        .auth
        .issue_admin_session(Utc::now())
        .map_err(|error| internal_error(error, &request_id))?;
    let secure = if state.secure_admin_cookie {
        "; Secure"
    } else {
        ""
    };
    let cookie = format!(
        "admin_session={token}; HttpOnly; Max-Age={}; Path=/; SameSite=lax{secure}",
        state.auth.admin_session_max_age_seconds()
    );
    let mut response = Json(AdminLoginResponse {
        message: "Logged in as admin".to_owned(),
    })
    .into_response();
    response.headers_mut().insert(
        SET_COOKIE,
        HeaderValue::from_str(&cookie).map_err(|error| internal_error(error, &request_id))?,
    );
    Ok(response)
}

#[utoipa::path(
    post,
    path = "/auth/admin/logout",
    operation_id = "adminLogout",
    tag = "auth",
    responses(
        (status = 200, description = "Admin session cleared", body = AdminLoginResponse),
        (status = 403, description = "Invalid request origin", body = newsly_contracts::ErrorEnvelope),
        (status = 409, description = "Stale runtime owner", body = newsly_contracts::ErrorEnvelope)
    )
)]
pub(super) async fn logout(
    State(state): State<AppState>,
    headers: HeaderMap,
    _stamp: RouteOwnershipStamp,
) -> Result<Response, ApiError> {
    let request_id = request_id_from_headers(&headers);
    let secure = if state.secure_admin_cookie {
        "; Secure"
    } else {
        ""
    };
    let cookie = format!("admin_session=; HttpOnly; Max-Age=0; Path=/; SameSite=lax{secure}");
    let mut response = Json(AdminLoginResponse {
        message: "Logged out".to_owned(),
    })
    .into_response();
    response.headers_mut().insert(
        SET_COOKIE,
        HeaderValue::from_str(&cookie).map_err(|error| internal_error(error, &request_id))?,
    );
    Ok(response)
}

#[cfg(test)]
mod tests {
    use std::time::{Duration, Instant};

    use axum::http::header::{HOST, ORIGIN, REFERER};
    use axum::http::{HeaderMap, HeaderValue};

    use super::{
        AdminLoginThrottle, GLOBAL_BURST_THRESHOLD, MAX_CLIENT_BACKOFF_SECS, ThrottleDecision,
        ThrottleScope, validate_admin_origin,
    };

    #[test]
    fn admin_origin_allows_same_origin_and_blocks_subdomains_null_and_downgrades() {
        let mut ok_headers = HeaderMap::new();
        ok_headers.insert(HOST, HeaderValue::from_static("news.willemsavenue.com"));
        ok_headers.insert(
            ORIGIN,
            HeaderValue::from_static("https://news.willemsavenue.com"),
        );
        ok_headers.insert("sec-fetch-site", HeaderValue::from_static("same-origin"));
        assert!(validate_admin_origin(&ok_headers, "/admin/api-keys/create", true).is_ok());

        // Second production hostname matches its own Host header.
        let mut alt_host = HeaderMap::new();
        alt_host.insert(
            HOST,
            HeaderValue::from_static("racknerd-3b1b61d.willemsavenue.com:443"),
        );
        alt_host.insert(
            ORIGIN,
            HeaderValue::from_static("https://racknerd-3b1b61d.willemsavenue.com"),
        );
        assert!(validate_admin_origin(&alt_host, "/admin/users/rate-limits", true).is_ok());

        // Sibling subdomain on the same registrable domain is rejected.
        let mut subdomain = HeaderMap::new();
        subdomain.insert(HOST, HeaderValue::from_static("news.willemsavenue.com"));
        subdomain.insert(
            ORIGIN,
            HeaderValue::from_static("https://evil.willemsavenue.com"),
        );
        assert!(validate_admin_origin(&subdomain, "/admin/api-keys/create", true).is_err());

        // Sec-Fetch-Site: same-site (sibling subdomain) is rejected even without Origin.
        let mut same_site_fetch = HeaderMap::new();
        same_site_fetch.insert(HOST, HeaderValue::from_static("news.willemsavenue.com"));
        same_site_fetch.insert("sec-fetch-site", HeaderValue::from_static("same-site"));
        assert!(validate_admin_origin(&same_site_fetch, "/admin/api-keys/create", true).is_err());

        // Sandboxed opaque Origin: null is rejected.
        let mut null_origin = HeaderMap::new();
        null_origin.insert(HOST, HeaderValue::from_static("news.willemsavenue.com"));
        null_origin.insert(ORIGIN, HeaderValue::from_static("null"));
        assert!(validate_admin_origin(&null_origin, "/admin/users/rate-limits", true).is_err());

        // HTTP scheme downgrade against production HTTPS is rejected.
        let mut downgrade = HeaderMap::new();
        downgrade.insert(HOST, HeaderValue::from_static("news.willemsavenue.com"));
        downgrade.insert(
            ORIGIN,
            HeaderValue::from_static("http://news.willemsavenue.com"),
        );
        assert!(validate_admin_origin(&downgrade, "/auth/admin/logout", true).is_err());

        // Missing Origin and Referer is rejected on cookie-authenticated production writes...
        let mut missing = HeaderMap::new();
        missing.insert(HOST, HeaderValue::from_static("news.willemsavenue.com"));
        assert!(validate_admin_origin(&missing, "/admin/api-keys/create", true).is_err());
        assert!(validate_admin_origin(&missing, "/auth/admin/logout", true).is_err());
        // ...but non-browser login calls without Origin/Referer remain supported.
        assert!(validate_admin_origin(&missing, "/auth/admin/login", true).is_ok());

        // Referer fallback works when Origin is absent.
        let mut referer_ok = HeaderMap::new();
        referer_ok.insert(HOST, HeaderValue::from_static("news.willemsavenue.com"));
        referer_ok.insert(
            REFERER,
            HeaderValue::from_static("https://news.willemsavenue.com/admin/users"),
        );
        assert!(validate_admin_origin(&referer_ok, "/admin/users/rate-limits", true).is_ok());

        // Local development HTTP matches localhost port.
        let mut local_ok = HeaderMap::new();
        local_ok.insert(HOST, HeaderValue::from_static("127.0.0.1:8000"));
        local_ok.insert(ORIGIN, HeaderValue::from_static("http://127.0.0.1:8000"));
        assert!(validate_admin_origin(&local_ok, "/admin/invites/config", false).is_ok());
    }

    #[test]
    fn login_throttle_applies_bounded_slowdown_and_clears_on_success() {
        let throttle = AdminLoginThrottle::new();
        let start = Instant::now();

        // First two failures incur no cooldown.
        assert_eq!(throttle.check("ip-a", start), ThrottleDecision::Allowed);
        assert_eq!(throttle.record_failure("ip-a", start), (1, 0));
        assert_eq!(throttle.check("ip-a", start), ThrottleDecision::Allowed);
        assert_eq!(throttle.record_failure("ip-a", start), (2, 0));
        assert_eq!(throttle.check("ip-a", start), ThrottleDecision::Allowed);

        // Third failure triggers a 2s cooldown, doubling up to the 30s cap.
        assert_eq!(throttle.record_failure("ip-a", start), (3, 2));
        assert_eq!(
            throttle.check("ip-a", start + Duration::from_millis(500)),
            ThrottleDecision::Throttled {
                scope: ThrottleScope::Client,
                retry_after_seconds: 2,
            }
        );

        let after_2s = start + Duration::from_secs(2);
        assert_eq!(throttle.check("ip-a", after_2s), ThrottleDecision::Allowed);
        assert_eq!(throttle.record_failure("ip-a", after_2s), (4, 4));

        // Repeated failures stay capped at MAX_CLIENT_BACKOFF_SECS (no hard lockout).
        let mut now = after_2s + Duration::from_secs(4);
        for _ in 0..6 {
            let (_, cooldown) = throttle.record_failure("ip-a", now);
            assert!(cooldown <= MAX_CLIENT_BACKOFF_SECS);
            now += Duration::from_secs(cooldown);
        }
        assert_eq!(throttle.check("ip-a", now), ThrottleDecision::Allowed);

        // Another client is unaffected by ip-a's per-client backoff.
        assert_eq!(throttle.check("ip-b", start), ThrottleDecision::Allowed);

        // A valid login resets the client streak immediately.
        throttle.record_success("ip-a");
        assert_eq!(throttle.record_failure("ip-a", now), (1, 0));
    }

    #[test]
    fn login_throttle_paces_distributed_global_bursts_without_long_lockout() {
        let throttle = AdminLoginThrottle::new();
        let start = Instant::now();

        for index in 0..GLOBAL_BURST_THRESHOLD {
            throttle.record_failure(&format!("bot-{index}"), start);
        }

        // Fresh IP sees only the short global pacing cooldown, then can log in cleanly.
        assert_eq!(
            throttle.check("operator", start + Duration::from_millis(200)),
            ThrottleDecision::Throttled {
                scope: ThrottleScope::Global,
                retry_after_seconds: 2,
            }
        );
        assert_eq!(
            throttle.check("operator", start + Duration::from_secs(2)),
            ThrottleDecision::Allowed
        );
    }

    #[tokio::test]
    async fn origin_middleware_enforces_same_origin_over_real_http() {
        use axum::Router;
        use axum::routing::{get, post};

        let app = Router::new()
            .route("/admin/users", get(|| async { "ok" }))
            .route("/admin/api-keys/create", post(|| async { "created" }))
            .route("/auth/admin/login", post(|| async { "logged-in" }))
            .layer(axum::middleware::from_fn(|request, next| {
                super::enforce_admin_origin_with_policy(true, request, next)
            }));

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server = tokio::spawn(async move {
            let _ = axum::serve(listener, app).await;
        });

        let client = reqwest::Client::new();
        let base = format!("http://{addr}");

        // Safe GET works without Origin.
        let get_resp = client
            .get(format!("{base}/admin/users"))
            .header("host", "news.willemsavenue.com")
            .send()
            .await
            .unwrap();
        assert_eq!(get_resp.status(), axum::http::StatusCode::OK);

        // Same-origin HTTPS POST succeeds.
        let ok_post = client
            .post(format!("{base}/admin/api-keys/create"))
            .header("host", "news.willemsavenue.com")
            .header("origin", "https://news.willemsavenue.com")
            .header("sec-fetch-site", "same-origin")
            .send()
            .await
            .unwrap();
        assert_eq!(ok_post.status(), axum::http::StatusCode::OK);

        // Sibling subdomain POST is rejected with 403 invalid_origin.
        let subdomain_post = client
            .post(format!("{base}/admin/api-keys/create"))
            .header("host", "news.willemsavenue.com")
            .header("origin", "https://evil.willemsavenue.com")
            .header("sec-fetch-site", "same-site")
            .send()
            .await
            .unwrap();
        assert_eq!(subdomain_post.status(), axum::http::StatusCode::FORBIDDEN);
        let body: serde_json::Value = subdomain_post.json().await.unwrap();
        assert_eq!(body["code"], "invalid_origin");

        // Opaque Origin: null is rejected with 403.
        let null_post = client
            .post(format!("{base}/admin/api-keys/create"))
            .header("host", "news.willemsavenue.com")
            .header("origin", "null")
            .send()
            .await
            .unwrap();
        assert_eq!(null_post.status(), axum::http::StatusCode::FORBIDDEN);

        // Production cookie write without Origin/Referer is rejected with 403.
        let missing_origin = client
            .post(format!("{base}/admin/api-keys/create"))
            .header("host", "news.willemsavenue.com")
            .send()
            .await
            .unwrap();
        assert_eq!(missing_origin.status(), axum::http::StatusCode::FORBIDDEN);

        // Non-browser login without Origin/Referer remains allowed.
        let cli_login = client
            .post(format!("{base}/auth/admin/login"))
            .header("host", "news.willemsavenue.com")
            .send()
            .await
            .unwrap();
        assert_eq!(cli_login.status(), axum::http::StatusCode::OK);

        server.abort();
    }
}
