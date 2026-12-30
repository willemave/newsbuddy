use std::fmt::Write as _;

use axum::extract::rejection::PathRejection;
use axum::extract::{Form, FromRequest, OriginalUri, Path, Query, State};
use axum::http::header::LOCATION;
use axum::http::{HeaderMap, HeaderValue, Request, StatusCode};
use axum::response::{Html, IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Router, body::Body};
use newsly_db::{
    AdminUsersSnapshot, UpdateAppRateLimitSettings, UpdateUserRateLimitOverrides,
    UserActivityRepositoryError, load_admin_users_snapshot, update_rate_limit_settings,
    upsert_user_rate_limit_overrides,
};
use serde::Deserialize;
use utoipa::ToSchema;

use crate::admin_api_keys::{admin_login_redirect, escape_html, has_valid_admin_session};
use crate::error::ApiError;
use crate::gateway::RouteOwnershipStamp;
use crate::write_support::{internal_error, not_found};
use crate::{AppState, request_id_from_headers};

const MAX_DAILY_CAP: i32 = 1_000_000;

#[derive(Debug, Deserialize)]
pub(super) struct AdminUsersQuery {
    user_id: Option<String>,
    event_type: Option<String>,
    limit: Option<String>,
    saved: Option<String>,
}

#[derive(Debug, Deserialize, ToSchema)]
#[schema(as = Body_adminUpdateRateLimits)]
struct UpdateGlobalRateLimitsForm {
    #[serde(rename = "daily_learning_decks_limit")]
    learning_decks: i32,
    #[serde(rename = "daily_audio_episodes_limit")]
    audio_episodes: i32,
    #[serde(rename = "daily_chat_turns_limit")]
    chat_turns: i32,
    #[serde(rename = "daily_transcriptions_limit")]
    transcriptions: i32,
}

#[derive(Debug, Deserialize, ToSchema)]
#[schema(as = Body_adminUpdateUserRateLimits)]
struct UpdateUserRateLimitsForm {
    #[serde(rename = "daily_learning_decks_limit")]
    learning_decks: Option<String>,
    #[serde(rename = "daily_audio_episodes_limit")]
    audio_episodes: Option<String>,
    #[serde(rename = "daily_chat_turns_limit")]
    chat_turns: Option<String>,
    #[serde(rename = "daily_transcriptions_limit")]
    transcriptions: Option<String>,
}

pub(super) fn router() -> Router<AppState> {
    Router::new()
        .route("/admin/users", get(users_page))
        .route("/admin/users/rate-limits", post(update_global_rate_limits))
        .route(
            "/admin/users/{user_id}/rate-limits",
            post(update_user_rate_limits),
        )
}

#[utoipa::path(
    get,
    path = "/admin/users",
    operation_id = "adminUsersPage",
    tag = "admin",
    params(
        ("user_id" = Option<String>, Query),
        ("event_type" = Option<String>, Query),
        ("limit" = Option<String>, Query),
        ("saved" = Option<String>, Query)
    ),
    responses(
        (status = 200, description = "Admin users activity and daily caps page", content_type = "text/html", body = String),
        (status = 303, description = "Admin login required"),
        (status = 409, description = "Stale runtime owner", body = newsly_contracts::ErrorEnvelope),
        (status = 500, description = "Internal server error", body = newsly_contracts::ErrorEnvelope)
    )
)]
pub(super) async fn users_page(
    State(state): State<AppState>,
    OriginalUri(uri): OriginalUri,
    headers: HeaderMap,
    _stamp: RouteOwnershipStamp,
    Query(query): Query<AdminUsersQuery>,
) -> Result<Response, ApiError> {
    if !has_valid_admin_session(&state, &headers) {
        return Ok(admin_login_redirect(uri.path()));
    }
    let request_id = request_id_from_headers(&headers);
    let user_filter = query
        .user_id
        .as_deref()
        .and_then(|value| value.trim().parse::<i64>().ok())
        .filter(|value| *value > 0);
    let event_filter = query
        .event_type
        .as_deref()
        .map(str::trim)
        .filter(|value| !value.is_empty());
    let limit = query
        .limit
        .as_deref()
        .and_then(|value| value.trim().parse::<i64>().ok())
        .unwrap_or(100)
        .clamp(1, 500);

    let snapshot =
        load_admin_users_snapshot(state.database.pool(), user_filter, event_filter, limit)
            .await
            .map_err(|error| internal_error(error, &request_id))?;
    Ok(Html(render_users_page(&snapshot, &query)).into_response())
}

#[utoipa::path(
    post,
    path = "/admin/users/rate-limits",
    operation_id = "adminUpdateRateLimits",
    tag = "admin",
    request_body(content = UpdateGlobalRateLimitsForm, content_type = "application/x-www-form-urlencoded"),
    responses(
        (status = 303, description = "Global daily caps saved or admin login required"),
        (status = 409, description = "Stale runtime owner", body = newsly_contracts::ErrorEnvelope),
        (status = 422, description = "Invalid daily cap value", body = newsly_contracts::ErrorEnvelope),
        (status = 500, description = "Internal server error", body = newsly_contracts::ErrorEnvelope)
    )
)]
pub(super) async fn update_global_rate_limits(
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
    let Form(form) = Form::<UpdateGlobalRateLimitsForm>::from_request(request, &state)
        .await
        .map_err(|error| ApiError::validation(error.to_string(), &request_id))?;

    validate_cap_range(
        "daily_learning_decks_limit",
        form.learning_decks,
        &request_id,
    )?;
    validate_cap_range(
        "daily_audio_episodes_limit",
        form.audio_episodes,
        &request_id,
    )?;
    validate_cap_range("daily_chat_turns_limit", form.chat_turns, &request_id)?;
    validate_cap_range(
        "daily_transcriptions_limit",
        form.transcriptions,
        &request_id,
    )?;

    let mut transaction =
        crate::write_support::begin_fenced(state.database.pool(), &stamp, &request_id).await?;
    let updated = update_rate_limit_settings(
        &mut transaction,
        UpdateAppRateLimitSettings {
            daily_learning_decks_limit: form.learning_decks,
            daily_audio_episodes_limit: form.audio_episodes,
            daily_chat_turns_limit: form.chat_turns,
            daily_transcriptions_limit: form.transcriptions,
        },
    )
    .await
    .map_err(|error| internal_error(error, &request_id))?;
    crate::write_support::commit(transaction, &request_id).await?;

    tracing::info!(
        decks = updated.daily_learning_decks_limit,
        audio_episodes = updated.daily_audio_episodes_limit,
        chat_turns = updated.daily_chat_turns_limit,
        transcriptions = updated.daily_transcriptions_limit,
        "admin updated global daily caps"
    );
    Ok(redirect_see_other("/admin/users?saved=global"))
}

#[utoipa::path(
    post,
    path = "/admin/users/{user_id}/rate-limits",
    operation_id = "adminUpdateUserRateLimits",
    tag = "admin",
    params(("user_id" = i64, Path, description = "User ID", minimum = 1)),
    request_body(content = UpdateUserRateLimitsForm, content_type = "application/x-www-form-urlencoded"),
    responses(
        (status = 303, description = "Per-user daily cap overrides saved or admin login required"),
        (status = 404, description = "User not found", body = newsly_contracts::ErrorEnvelope),
        (status = 409, description = "Stale runtime owner", body = newsly_contracts::ErrorEnvelope),
        (status = 422, description = "Invalid daily cap override", body = newsly_contracts::ErrorEnvelope),
        (status = 500, description = "Internal server error", body = newsly_contracts::ErrorEnvelope)
    )
)]
pub(super) async fn update_user_rate_limits(
    State(state): State<AppState>,
    path: Result<Path<i64>, PathRejection>,
    request: Request<Body>,
) -> Result<Response, ApiError> {
    let headers = request.headers().clone();
    let req_path = request.uri().path().to_owned();
    if !has_valid_admin_session(&state, &headers) {
        return Ok(admin_login_redirect(&req_path));
    }
    let request_id = request_id_from_headers(&headers);
    let user_id = crate::write_support::positive_path_id(path, "user_id", &request_id)?;
    let stamp = request
        .extensions()
        .get::<RouteOwnershipStamp>()
        .cloned()
        .ok_or_else(|| RouteOwnershipStamp::missing(&headers))?;
    let Form(form) = Form::<UpdateUserRateLimitsForm>::from_request(request, &state)
        .await
        .map_err(|error| ApiError::validation(error.to_string(), &request_id))?;

    let overrides = UpdateUserRateLimitOverrides {
        daily_learning_decks_limit: parse_optional_cap(
            "daily_learning_decks_limit",
            form.learning_decks.as_deref(),
            &request_id,
        )?,
        daily_audio_episodes_limit: parse_optional_cap(
            "daily_audio_episodes_limit",
            form.audio_episodes.as_deref(),
            &request_id,
        )?,
        daily_chat_turns_limit: parse_optional_cap(
            "daily_chat_turns_limit",
            form.chat_turns.as_deref(),
            &request_id,
        )?,
        daily_transcriptions_limit: parse_optional_cap(
            "daily_transcriptions_limit",
            form.transcriptions.as_deref(),
            &request_id,
        )?,
    };

    let mut transaction =
        crate::write_support::begin_fenced(state.database.pool(), &stamp, &request_id).await?;
    upsert_user_rate_limit_overrides(&mut transaction, user_id, overrides)
        .await
        .map_err(|error| match error {
            UserActivityRepositoryError::UserNotFound(_) => {
                not_found("User not found", &request_id)
            }
            other => internal_error(other, &request_id),
        })?;
    crate::write_support::commit(transaction, &request_id).await?;

    tracing::info!(
        user_id,
        decks = ?overrides.daily_learning_decks_limit,
        audio_episodes = ?overrides.daily_audio_episodes_limit,
        chat_turns = ?overrides.daily_chat_turns_limit,
        transcriptions = ?overrides.daily_transcriptions_limit,
        "admin updated per-user daily cap overrides"
    );
    Ok(redirect_see_other("/admin/users?saved=user"))
}

fn validate_cap_range(name: &str, value: i32, request_id: &str) -> Result<(), ApiError> {
    if !(0..=MAX_DAILY_CAP).contains(&value) {
        return Err(ApiError::validation(
            format!("{name} must be between 0 and {MAX_DAILY_CAP}"),
            request_id,
        ));
    }
    Ok(())
}

fn parse_optional_cap(
    name: &str,
    raw: Option<&str>,
    request_id: &str,
) -> Result<Option<i32>, ApiError> {
    let Some(trimmed) = raw.map(str::trim).filter(|value| !value.is_empty()) else {
        return Ok(None);
    };
    let parsed = trimmed
        .parse::<i32>()
        .map_err(|_| ApiError::validation(format!("{name} must be an integer"), request_id))?;
    validate_cap_range(name, parsed, request_id)?;
    Ok(Some(parsed))
}

fn redirect_see_other(location: &'static str) -> Response {
    let mut response = StatusCode::SEE_OTHER.into_response();
    response
        .headers_mut()
        .insert(LOCATION, HeaderValue::from_static(location));
    response
}

fn render_users_page(snapshot: &AdminUsersSnapshot, query: &AdminUsersQuery) -> String {
    let mut html = crate::admin_shell::admin_shell("Users & Daily Caps");
    html.push_str("<main><nav><a href=\"/admin/\">Dashboard</a> · <a href=\"/admin/users\">Users &amp; Caps</a> · <a href=\"/admin/api-keys\">API Keys</a> · <a href=\"/admin/feedback\">Feedback</a> · <a href=\"/admin/vendor-usage\">Usage</a> · <a href=\"/admin/logs\">Logs</a></nav><h1>Users, Activity &amp; Daily Caps</h1>");

    match query.saved.as_deref() {
        Some("global") => html.push_str("<p><strong>Saved global daily caps.</strong></p>"),
        Some("user") => {
            html.push_str("<p><strong>Saved per-user daily cap overrides.</strong></p>");
        }
        _ => {}
    }

    render_global_caps_section(&mut html, &snapshot.settings);
    render_users_table(&mut html, snapshot);
    render_recent_activity_section(&mut html, snapshot, query);
    html.push_str("</main></body></html>");
    html
}

fn render_global_caps_section(html: &mut String, settings: &newsly_db::AppRateLimitSettings) {
    let _ = write!(
        html,
        "<section><h2>Global daily caps (per user, UTC day)</h2>\
         <p>Default per-user cap (<code>0</code> disables a feature for users without a per-user override). Last updated: {}</p>\
         <form method=\"post\" action=\"/admin/users/rate-limits\">\
         <label>Learning Decks / day <input type=\"number\" min=\"0\" max=\"{MAX_DAILY_CAP}\" name=\"daily_learning_decks_limit\" value=\"{}\" required></label>\
         <label>Audio Episodes / day <input type=\"number\" min=\"0\" max=\"{MAX_DAILY_CAP}\" name=\"daily_audio_episodes_limit\" value=\"{}\" required></label>\
         <label>Chat Turns / day <input type=\"number\" min=\"0\" max=\"{MAX_DAILY_CAP}\" name=\"daily_chat_turns_limit\" value=\"{}\" required></label>\
         <label>Transcriptions (attempts) / day <input type=\"number\" min=\"0\" max=\"{MAX_DAILY_CAP}\" name=\"daily_transcriptions_limit\" value=\"{}\" required></label>\
         <button type=\"submit\">Save global caps</button>\
         </form></section>",
        settings.updated_at.to_rfc3339(),
        settings.daily_learning_decks_limit,
        settings.daily_audio_episodes_limit,
        settings.daily_chat_turns_limit,
        settings.daily_transcriptions_limit,
    );
}

fn render_users_table(html: &mut String, snapshot: &AdminUsersSnapshot) {
    let settings = &snapshot.settings;
    html.push_str("<h2>Users &amp; today's usage (UTC)</h2><table><thead><tr><th>User</th><th>Status</th><th>Last active</th><th>Today (Decks / Audio / Chat / Transcriptions attempts)</th><th>7d / Saves / Sources</th><th>Per-user overrides (blank = default)</th></tr></thead><tbody>");
    for user in &snapshot.users {
        let eff_decks = user
            .override_decks_limit
            .unwrap_or(settings.daily_learning_decks_limit);
        let eff_audio = user
            .override_audio_episodes_limit
            .unwrap_or(settings.daily_audio_episodes_limit);
        let eff_chat = user
            .override_chat_turns_limit
            .unwrap_or(settings.daily_chat_turns_limit);
        let eff_trans = user
            .override_transcriptions_limit
            .unwrap_or(settings.daily_transcriptions_limit);
        let status_parts = [
            if user.is_active { "active" } else { "inactive" },
            if user.has_completed_onboarding {
                "onboarded"
            } else {
                "onboarding"
            },
            if user.is_admin { "admin" } else { "user" },
        ]
        .join(" · ");
        let last_active = user
            .last_activity_at
            .map_or_else(|| "never".to_owned(), |ts| ts.to_rfc3339());
        let name_line = user
            .full_name
            .as_deref()
            .filter(|name| !name.trim().is_empty())
            .map_or_else(String::new, |name| {
                format!("<br><small>{}</small>", escape_html(name))
            });

        let _ = write!(
            html,
            "<tr>\
             <td><a href=\"/admin/users?user_id={}\">#{} {}</a>{}</td>\
             <td>{}<br><small>joined {}</small></td>\
             <td>{}</td>\
             <td>Decks: {}/{}<br>Audio: {}/{}<br>Chat: {}/{}<br>Transc: {}/{}</td>\
             <td>7d: {}<br>Saves: {}<br>Sources: {}</td>\
             <td><form method=\"post\" action=\"/admin/users/{}/rate-limits\">\
               D:<input style=\"width:4.5rem\" type=\"number\" min=\"0\" max=\"{MAX_DAILY_CAP}\" name=\"daily_learning_decks_limit\" value=\"{}\" placeholder=\"{}\">\
               A:<input style=\"width:4.5rem\" type=\"number\" min=\"0\" max=\"{MAX_DAILY_CAP}\" name=\"daily_audio_episodes_limit\" value=\"{}\" placeholder=\"{}\"><br>\
               C:<input style=\"width:4.5rem\" type=\"number\" min=\"0\" max=\"{MAX_DAILY_CAP}\" name=\"daily_chat_turns_limit\" value=\"{}\" placeholder=\"{}\">\
               T:<input style=\"width:4.5rem\" type=\"number\" min=\"0\" max=\"{MAX_DAILY_CAP}\" name=\"daily_transcriptions_limit\" value=\"{}\" placeholder=\"{}\">\
               <button type=\"submit\">Save</button>\
             </form></td>\
             </tr>",
            user.user_id,
            user.user_id,
            escape_html(&user.email),
            name_line,
            status_parts,
            user.created_at.format("%Y-%m-%d"),
            escape_html(&last_active),
            user.today_decks,
            eff_decks,
            user.today_audio_episodes,
            eff_audio,
            user.today_chat_turns,
            eff_chat,
            user.today_transcriptions,
            eff_trans,
            user.events_7d,
            user.saved_count,
            user.active_sources_count,
            user.user_id,
            opt_i32_value(user.override_decks_limit),
            settings.daily_learning_decks_limit,
            opt_i32_value(user.override_audio_episodes_limit),
            settings.daily_audio_episodes_limit,
            opt_i32_value(user.override_chat_turns_limit),
            settings.daily_chat_turns_limit,
            opt_i32_value(user.override_transcriptions_limit),
            settings.daily_transcriptions_limit,
        );
    }
    html.push_str("</tbody></table>");
}

fn render_recent_activity_section(
    html: &mut String,
    snapshot: &AdminUsersSnapshot,
    query: &AdminUsersQuery,
) {
    let _ = write!(
        html,
        "<h2>Recent user activity</h2>\
         <form method=\"get\" action=\"/admin/users\">\
         User ID: <input style=\"width:6rem\" name=\"user_id\" value=\"{}\">\
         Event: <input style=\"width:14rem\" name=\"event_type\" value=\"{}\" placeholder=\"chat_turn, learning_deck_created...\">\
         Limit: <input style=\"width:5rem\" name=\"limit\" value=\"{}\">\
         <button type=\"submit\">Filter</button> <a href=\"/admin/users\">Reset</a>\
         </form>\
         <table><thead><tr><th>Time (UTC)</th><th>User</th><th>Event</th><th>Resource</th><th>Detail</th></tr></thead><tbody>",
        escape_html(query.user_id.as_deref().unwrap_or("")),
        escape_html(query.event_type.as_deref().unwrap_or("")),
        escape_html(query.limit.as_deref().unwrap_or("100")),
    );
    for event in &snapshot.recent_activity {
        let detail_text = if event.detail.is_object()
            && event
                .detail
                .as_object()
                .is_some_and(serde_json::Map::is_empty)
        {
            String::new()
        } else {
            event.detail.to_string()
        };
        let _ = write!(
            html,
            "<tr><td>{}</td><td><a href=\"/admin/users?user_id={}\">#{} {}</a></td><td><code>{}</code></td><td>{}</td><td><pre>{}</pre></td></tr>",
            event.created_at.to_rfc3339(),
            event.user_id,
            event.user_id,
            escape_html(&event.user_email),
            escape_html(&event.event_type),
            escape_html(event.resource_id.as_deref().unwrap_or("")),
            escape_html(&detail_text),
        );
    }
    html.push_str("</tbody></table>");
}

fn opt_i32_value(value: Option<i32>) -> String {
    value.map_or_else(String::new, |number| number.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_optional_cap_accepts_blank_and_rejects_negative_or_huge() {
        assert_eq!(parse_optional_cap("decks", None, "req").unwrap(), None);
        assert_eq!(
            parse_optional_cap("decks", Some("   "), "req").unwrap(),
            None
        );
        assert_eq!(
            parse_optional_cap("decks", Some("25"), "req").unwrap(),
            Some(25)
        );
        assert!(parse_optional_cap("decks", Some("-1"), "req").is_err());
        assert!(parse_optional_cap("decks", Some("abc"), "req").is_err());
        assert!(parse_optional_cap("decks", Some("2000000"), "req").is_err());
    }
}
