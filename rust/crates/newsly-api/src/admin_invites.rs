use std::fmt::Write as _;

use axum::body::Body;
use axum::extract::{Form, FromRequest, OriginalUri, Query, State};
use axum::http::header::LOCATION;
use axum::http::{HeaderMap, HeaderValue, Request, StatusCode};
use axum::response::{Html, IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Router, http};
use newsly_db::{
    AdminBetaInvitesSnapshot, BetaInviteMode, BetaInviteStatus, UpdateBetaInviteConfig,
    load_admin_beta_invites_snapshot, update_beta_invite_config,
};
use serde::Deserialize;
use utoipa::ToSchema;

use crate::admin_api_keys::{admin_login_redirect, escape_html, has_valid_admin_session};
use crate::admin_shell::{ADMIN_CLOSE, AdminSection, admin_shell, fmt_count, fmt_time};
use crate::config::validate_testflight_public_url;
use crate::error::ApiError;
use crate::gateway::RouteOwnershipStamp;
use crate::public_invites::EffectiveInvitePolicy;
use crate::write_support::internal_error;
use crate::{AppState, request_id_from_headers};

#[derive(Debug, Deserialize)]
pub(super) struct AdminInvitesQuery {
    status: Option<String>,
    saved: Option<String>,
    error: Option<String>,
}

#[derive(Debug, Deserialize, ToSchema)]
#[schema(as = Body_adminUpdateInviteConfig)]
struct UpdateInviteConfigForm {
    mode: String,
    #[serde(default)]
    testflight_url: String,
}

pub(super) fn router() -> Router<AppState> {
    Router::new()
        .route("/admin/invites", get(invites_page))
        .route("/admin/invites/config", post(update_invite_config))
}

#[utoipa::path(
    get,
    path = "/admin/invites",
    operation_id = "adminInvitesPage",
    tag = "admin",
    params(
        ("status" = Option<String>, Query),
        ("saved" = Option<String>, Query),
        ("error" = Option<String>, Query)
    ),
    responses(
        (status = 200, description = "Admin beta invites and mode toggle page", content_type = "text/html", body = String),
        (status = 303, description = "Admin login required"),
        (status = 409, description = "Stale runtime owner", body = newsly_contracts::ErrorEnvelope),
        (status = 500, description = "Internal server error", body = newsly_contracts::ErrorEnvelope)
    )
)]
pub(super) async fn invites_page(
    State(state): State<AppState>,
    OriginalUri(uri): OriginalUri,
    headers: HeaderMap,
    _stamp: RouteOwnershipStamp,
    Query(query): Query<AdminInvitesQuery>,
) -> Result<Response, ApiError> {
    if !has_valid_admin_session(&state, &headers) {
        return Ok(admin_login_redirect(uri.path()));
    }
    let request_id = request_id_from_headers(&headers);
    let status_filter = query.status.as_deref().and_then(BetaInviteStatus::parse);

    let snapshot = load_admin_beta_invites_snapshot(state.database.pool(), status_filter, 500)
        .await
        .map_err(|error| internal_error(error, &request_id))?;

    Ok(Html(render_invites_page(
        &snapshot,
        status_filter,
        state.beta_invite_default_mode,
        state.testflight_public_url.as_deref(),
        query.saved.as_deref(),
        query.error.as_deref(),
    ))
    .into_response())
}

#[utoipa::path(
    post,
    path = "/admin/invites/config",
    operation_id = "adminUpdateInviteConfig",
    tag = "admin",
    request_body(content = UpdateInviteConfigForm, content_type = "application/x-www-form-urlencoded"),
    responses(
        (status = 303, description = "Invite mode saved or admin login required"),
        (status = 403, description = "Invalid request origin", body = newsly_contracts::ErrorEnvelope),
        (status = 409, description = "Stale runtime owner", body = newsly_contracts::ErrorEnvelope),
        (status = 422, description = "Invalid invite config value", body = newsly_contracts::ErrorEnvelope),
        (status = 500, description = "Internal server error", body = newsly_contracts::ErrorEnvelope)
    )
)]
pub(super) async fn update_invite_config(
    State(state): State<AppState>,
    request: Request<Body>,
) -> Result<Response, ApiError> {
    let headers = request.headers().clone();
    let path = request.uri().path().to_owned();
    if !has_valid_admin_session(&state, &headers) {
        return Ok(admin_login_redirect(&path));
    }
    let request_id = request_id_from_headers(&headers);
    let stamp = request
        .extensions()
        .get::<RouteOwnershipStamp>()
        .cloned()
        .ok_or_else(|| RouteOwnershipStamp::missing(&headers))?;
    let Form(form) = Form::<UpdateInviteConfigForm>::from_request(request, &state)
        .await
        .map_err(|error| ApiError::validation(error.to_string(), &request_id))?;

    let mode_override = match form.mode.trim().to_ascii_lowercase().as_str() {
        "waitlist" => Some(BetaInviteMode::Waitlist),
        "open" => Some(BetaInviteMode::Open),
        "default" | "" => None,
        _ => {
            return Ok(redirect_see_other("/admin/invites?error=invalid_mode"));
        }
    };

    let trimmed_url = form.testflight_url.trim();
    let testflight_url_override = if trimmed_url.is_empty() {
        None
    } else if let Some(valid) = validate_testflight_public_url(trimmed_url) {
        Some(valid)
    } else {
        return Ok(redirect_see_other("/admin/invites?error=invalid_url"));
    };

    let mut transaction =
        crate::write_support::begin_fenced(state.database.pool(), &stamp, &request_id).await?;
    let updated = update_beta_invite_config(
        &mut transaction,
        &UpdateBetaInviteConfig {
            mode_override,
            testflight_url_override,
        },
    )
    .await
    .map_err(|error| internal_error(error, &request_id))?;
    crate::write_support::commit(transaction, &request_id).await?;

    tracing::info!(
        mode_override = ?updated.mode_override,
        testflight_url_override_configured = updated.testflight_url_override.is_some(),
        "admin updated beta invite configuration"
    );
    Ok(redirect_see_other("/admin/invites?saved=1"))
}

fn redirect_see_other(location: &str) -> Response {
    let mut response = StatusCode::SEE_OTHER.into_response();
    if let Ok(value) = HeaderValue::from_str(location) {
        response.headers_mut().insert(LOCATION, value);
    }
    response.headers_mut().insert(
        http::header::CACHE_CONTROL,
        HeaderValue::from_static("no-store"),
    );
    response
}

fn render_invites_page(
    snapshot: &AdminBetaInvitesSnapshot,
    status_filter: Option<BetaInviteStatus>,
    default_mode: BetaInviteMode,
    env_testflight_url: Option<&str>,
    saved: Option<&str>,
    error: Option<&str>,
) -> String {
    let effective_policy =
        EffectiveInvitePolicy::resolve(&snapshot.config, default_mode, env_testflight_url);
    let requested_mode = snapshot.config.mode_override.unwrap_or(default_mode);
    let effective_is_open = matches!(effective_policy, EffectiveInvitePolicy::Open { .. });
    let open_missing_url = matches!(requested_mode, BetaInviteMode::Open) && !effective_is_open;

    let mut html = admin_shell("Beta invites", Some(AdminSection::Invites));
    html.push_str(
        r#"<div class="head"><div><h1>Beta invites</h1><p class="lede">Control whether "Get an invite" on the landing page shows the TestFlight link right away or waitlists new signups.</p></div></div>"#,
    );
    append_invite_notices(&mut html, saved, error, open_missing_url);
    append_admission_panel(
        &mut html,
        requested_mode,
        effective_is_open,
        snapshot.config.testflight_url_override.as_deref(),
        env_testflight_url,
    );
    append_requests_section(&mut html, snapshot, status_filter);
    html.push_str(
        r#"<script>(function(){var b=document.getElementById("copy-waitlisted");if(!b||!navigator.clipboard)return;b.addEventListener("click",function(){var orig=b.textContent;navigator.clipboard.writeText(b.dataset.emails||"").then(function(){b.textContent="Copied";setTimeout(function(){b.textContent=orig},1600)})})})();</script>"#,
    );
    html.push_str(ADMIN_CLOSE);
    html
}

fn append_invite_notices(
    html: &mut String,
    saved: Option<&str>,
    error: Option<&str>,
    open_missing_url: bool,
) {
    if saved == Some("1") {
        html.push_str(r#"<div class="notice">Invite settings saved.</div>"#);
    }
    match error {
        Some("invalid_url") => {
            html.push_str(r#"<div class="notice bad">TestFlight URL must start with <code>https://testflight.apple.com/</code> (or leave blank to clear).</div>"#);
        }
        Some("invalid_mode") => {
            html.push_str(r#"<div class="notice bad">Invalid invite mode selected.</div>"#);
        }
        _ => {}
    }
    if open_missing_url {
        html.push_str(r#"<div class="notice bad">Mode is set to Open, but no valid TestFlight URL is configured — public signups fail closed to Waitlist until you add one.</div>"#);
    }
}

fn append_admission_panel(
    html: &mut String,
    requested_mode: BetaInviteMode,
    effective_is_open: bool,
    stored_url_override: Option<&str>,
    env_testflight_url: Option<&str>,
) {
    let selected_waitlist = if matches!(requested_mode, BetaInviteMode::Waitlist) {
        " selected"
    } else {
        ""
    };
    let selected_open = if matches!(requested_mode, BetaInviteMode::Open) {
        " selected"
    } else {
        ""
    };
    let stored_url = stored_url_override.unwrap_or("");
    let env_hint = env_testflight_url.map_or_else(
        || "No TESTFLIGHT_PUBLIC_URL set in environment.".to_owned(),
        |url| format!("Environment fallback: <code>{}</code>", escape_html(url)),
    );
    let live_badge = if effective_is_open {
        r#"<span class="pill ok">Live: Open (shows TestFlight link)</span>"#
    } else {
        r#"<span class="pill warn">Live: Waitlist (demand too high)</span>"#
    };

    let _ = write!(
        html,
        r#"<section class="panel" style="margin-bottom:1.5rem">
  <div class="head" style="margin-bottom:.75rem"><h2 style="margin:0">Admission mode</h2>{live_badge}</div>
  <form class="inline" method="post" action="/admin/invites/config">
    <label>Mode
      <select name="mode">
        <option value="waitlist"{selected_waitlist}>Waitlist (demand too high)</option>
        <option value="open"{selected_open}>Open (show TestFlight link)</option>
      </select>
    </label>
    <label style="flex:1;min-width:260px">Public TestFlight URL
      <input name="testflight_url" type="url" value="{stored_url}" placeholder="https://testflight.apple.com/join/..." style="width:100%">
    </label>
    <button type="submit">Save</button>
  </form>
  <p class="muted" style="margin:.6rem 0 0"><small>{env_hint}</small></p>
</section>"#,
        stored_url = escape_html(stored_url),
    );
}

fn append_requests_section(
    html: &mut String,
    snapshot: &AdminBetaInvitesSnapshot,
    status_filter: Option<BetaInviteStatus>,
) {
    let all_current = if status_filter.is_none() {
        r#" aria-current="true""#
    } else {
        ""
    };
    let waitlisted_current = if matches!(status_filter, Some(BetaInviteStatus::Waitlisted)) {
        r#" aria-current="true""#
    } else {
        ""
    };
    let admitted_current = if matches!(status_filter, Some(BetaInviteStatus::Admitted)) {
        r#" aria-current="true""#
    } else {
        ""
    };

    let waitlisted_emails: Vec<&str> = snapshot
        .requests
        .iter()
        .filter(|row| matches!(row.status, BetaInviteStatus::Waitlisted))
        .map(|row| row.email_raw.as_str())
        .collect();
    let copy_button = if waitlisted_emails.is_empty() {
        String::new()
    } else {
        format!(
            r#"<button type="button" class="quiet" id="copy-waitlisted" data-emails="{emails}">Copy waitlisted emails ({count})</button>"#,
            emails = escape_html(&waitlisted_emails.join(", ")),
            count = waitlisted_emails.len(),
        )
    };

    let _ = write!(
        html,
        r#"<div class="head" style="margin-bottom:.75rem">
  <div>
    <h2 style="margin:0 0 .25rem">Requests</h2>
    <p class="muted" style="margin:0">{total} total · {waitlisted} waitlisted · {admitted} admitted</p>
  </div>
  <div style="display:flex;gap:.6rem;align-items:center;flex-wrap:wrap">
    {copy_button}
    <div class="seg" role="navigation" aria-label="Filter invite requests">
      <a href="/admin/invites"{all_current}>All</a>
      <a href="/admin/invites?status=waitlisted"{waitlisted_current}>Waitlisted</a>
      <a href="/admin/invites?status=admitted"{admitted_current}>Admitted</a>
    </div>
  </div>
</div>"#,
        total = fmt_count(snapshot.counts.total),
        waitlisted = fmt_count(snapshot.counts.waitlisted),
        admitted = fmt_count(snapshot.counts.admitted),
    );

    html.push_str(r#"<div class="table-wrap"><table><thead><tr><th>Email</th><th>Status</th><th>Joined</th><th>Admitted</th></tr></thead><tbody>"#);
    if snapshot.requests.is_empty() {
        html.push_str(r#"<tr><td colspan="4" class="empty">No invite requests yet.</td></tr>"#);
    } else {
        for row in &snapshot.requests {
            let pill = match row.status {
                BetaInviteStatus::Admitted => r#"<span class="pill ok">Admitted</span>"#,
                BetaInviteStatus::Waitlisted => r#"<span class="pill warn">Waitlisted</span>"#,
            };
            let joined = fmt_time(row.created_at);
            let admitted = row.admitted_at.map_or_else(|| "—".to_owned(), fmt_time);
            let _ = write!(
                html,
                r#"<tr><td>{email}</td><td class="nowrap">{pill}</td><td class="nowrap">{joined}</td><td class="nowrap">{admitted}</td></tr>"#,
                email = escape_html(&row.email_raw),
            );
        }
    }
    html.push_str("</tbody></table></div>");
}
