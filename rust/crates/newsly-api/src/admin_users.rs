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
use crate::admin_shell::{ADMIN_CLOSE, AdminSection, admin_shell, fmt_count, fmt_time};
use crate::error::ApiError;
use crate::gateway::RouteOwnershipStamp;
use crate::write_support::{internal_error, not_found};
use crate::{AppState, request_id_from_headers};
use percent_encoding::{NON_ALPHANUMERIC, utf8_percent_encode};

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
    Ok(Html(render_users_page(&snapshot, &query, user_filter, limit)).into_response())
}

#[utoipa::path(
    post,
    path = "/admin/users/rate-limits",
    operation_id = "adminUpdateRateLimits",
    tag = "admin",
    request_body(content = UpdateGlobalRateLimitsForm, content_type = "application/x-www-form-urlencoded"),
    responses(
        (status = 303, description = "Global daily caps saved or admin login required"),
        (status = 403, description = "Invalid request origin", body = newsly_contracts::ErrorEnvelope),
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
        (status = 403, description = "Invalid request origin", body = newsly_contracts::ErrorEnvelope),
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

/// The four capped features, in display order: column label, form field, global limit,
/// per-user override, and today's usage.
struct CapColumn {
    label: &'static str,
    field: &'static str,
    global: i32,
}

fn cap_columns(settings: &newsly_db::AppRateLimitSettings) -> [CapColumn; 4] {
    [
        CapColumn {
            label: "Decks",
            field: "daily_learning_decks_limit",
            global: settings.daily_learning_decks_limit,
        },
        CapColumn {
            label: "Audio",
            field: "daily_audio_episodes_limit",
            global: settings.daily_audio_episodes_limit,
        },
        CapColumn {
            label: "Chat turns",
            field: "daily_chat_turns_limit",
            global: settings.daily_chat_turns_limit,
        },
        CapColumn {
            label: "Transcriptions",
            field: "daily_transcriptions_limit",
            global: settings.daily_transcriptions_limit,
        },
    ]
}

fn user_caps(user: &newsly_db::AdminUserOverviewRow) -> [(i64, Option<i32>); 4] {
    [
        (user.today_decks, user.override_decks_limit),
        (
            user.today_audio_episodes,
            user.override_audio_episodes_limit,
        ),
        (user.today_chat_turns, user.override_chat_turns_limit),
        (
            user.today_transcriptions,
            user.override_transcriptions_limit,
        ),
    ]
}

fn render_users_page(
    snapshot: &AdminUsersSnapshot,
    query: &AdminUsersQuery,
    user_filter: Option<i64>,
    activity_limit: i64,
) -> String {
    let mut html = admin_shell("Users & caps", Some(AdminSection::Users));
    // The overview query returns at most 250 accounts, most recently active first.
    let scope = match (user_filter, snapshot.users.len()) {
        (Some(id), _) => format!("Account #{id}. <a href=\"/admin/users\">Show all accounts</a>."),
        (None, 1) => "1 account.".to_owned(),
        (None, 250) => "The 250 most recently active accounts.".to_owned(),
        (None, count) => format!("{count} accounts."),
    };
    let _ = write!(
        html,
        "<main><div class=\"head\"><div><h1>Users &amp; caps</h1><p class=\"lede\">{scope} Today's usage counts from midnight UTC.</p></div>\
         <label class=\"muted\" style=\"display:flex;flex-direction:column;gap:.2rem;font-size:12px\">Find a user<input id=\"user-search\" type=\"search\" placeholder=\"Name, email or #id\" autocomplete=\"off\"></label></div>"
    );
    match query.saved.as_deref() {
        Some("global") => {
            html.push_str(
                "<p class=\"notice\" role=\"status\">Saved the default daily limits.</p>",
            );
        }
        Some("user") => {
            html.push_str(
                "<p class=\"notice\" role=\"status\">Saved this user's daily limits.</p>",
            );
        }
        _ => {}
    }

    render_global_caps_section(&mut html, &snapshot.settings);
    render_users_table(&mut html, snapshot);
    render_recent_activity_section(&mut html, snapshot, query, activity_limit);
    html.push_str(
        "</main><script>(()=>{const input=document.getElementById('user-search');const rows=[...document.querySelectorAll('tr[data-user]')];input.addEventListener('input',()=>{const q=input.value.trim().toLowerCase();const id=q.match(/^#(\\d+)$/);rows.forEach(r=>{const key=r.dataset.user;r.hidden=q!==''&&(id?key.split(' ')[0]!==id[1]:!key.includes(q))})})})();</script>",
    );
    html.push_str(ADMIN_CLOSE);
    html
}

fn render_global_caps_section(html: &mut String, settings: &newsly_db::AppRateLimitSettings) {
    html.push_str("<section class=\"panel\"><h2 style=\"margin-top:0\">Default daily limits</h2><form class=\"inline\" method=\"post\" action=\"/admin/users/rate-limits\">");
    for column in cap_columns(settings) {
        let _ = write!(
            html,
            "<label>{}<input type=\"number\" min=\"0\" max=\"{MAX_DAILY_CAP}\" name=\"{}\" value=\"{}\" required></label>",
            column.label, column.field, column.global
        );
    }
    let _ = write!(
        html,
        "<button type=\"submit\">Save default limits</button></form><p class=\"muted\" style=\"margin:.75rem 0 0\">Each user gets these per UTC day unless they have their own limit. 0 turns a feature off. Transcriptions count attempts. Last changed {}.</p></section>",
        fmt_time(settings.updated_at)
    );
}

fn render_users_table(html: &mut String, snapshot: &AdminUsersSnapshot) {
    let columns = cap_columns(&snapshot.settings);
    html.push_str("<h2>Accounts</h2><div class=\"table-wrap\"><table><thead><tr><th>User</th><th>Status</th><th>Last active</th>");
    for column in &columns {
        let _ = write!(
            html,
            "<th class=\"num\">{}<br><small>today</small></th>",
            column.label
        );
    }
    html.push_str("<th class=\"num\">Events<br><small>7 days</small></th><th class=\"num\">Saved</th><th class=\"num\">Sources</th><th>Limits</th></tr></thead><tbody>");
    for user in &snapshot.users {
        render_user_row(html, user, &columns);
    }
    if snapshot.users.is_empty() {
        html.push_str("<tr><td colspan=\"11\" class=\"empty\">No users match.</td></tr>");
    }
    html.push_str("</tbody></table></div>");
}

fn render_user_row(
    html: &mut String,
    user: &newsly_db::AdminUserOverviewRow,
    columns: &[CapColumn; 4],
) {
    let name = user
        .full_name
        .as_deref()
        .filter(|name| !name.trim().is_empty());
    let search_key = format!(
        "{} {} {}",
        user.user_id,
        user.email.to_lowercase(),
        name.unwrap_or_default().to_lowercase()
    );
    let mut pills = Vec::new();
    if !user.is_active {
        pills.push("<span class=\"pill bad\">inactive</span>");
    }
    if !user.has_completed_onboarding {
        pills.push("<span class=\"pill warn\">onboarding</span>");
    }
    if user.is_admin {
        pills.push("<span class=\"pill\">admin</span>");
    }
    if pills.is_empty() {
        pills.push("<span class=\"pill ok\">active</span>");
    }
    let last_active = user
        .last_activity_at
        .map_or_else(|| "<span class=\"muted\">never</span>".to_owned(), fmt_time);
    let title = name.map_or_else(
        || escape_html(&user.email),
        |name| {
            format!(
                "{}<br><small>{}</small>",
                escape_html(name),
                escape_html(&user.email)
            )
        },
    );
    let _ = write!(
        html,
        "<tr data-user=\"{}\"><td><a href=\"/admin/users?user_id={}\">{title}</a> <small>#{}</small></td><td>{}<br><small>joined {}</small></td><td class=\"nowrap\">{last_active}</td>",
        escape_html(&search_key),
        user.user_id,
        user.user_id,
        pills.join(" "),
        user.created_at.format("%b %-d, %Y"),
    );
    for (column, (used, custom)) in columns.iter().zip(user_caps(user)) {
        let limit = custom.unwrap_or(column.global);
        // A zero limit with no use is a feature switched off, not a user over their cap.
        let class = if limit == 0 && used == 0 {
            " muted"
        } else if i64::from(limit) <= used {
            " over"
        } else if used * 5 >= i64::from(limit) * 4 {
            " near"
        } else {
            ""
        };
        let marker = if custom.is_some() {
            " <small title=\"Custom limit for this user\">custom</small>"
        } else {
            ""
        };
        let _ = write!(
            html,
            "<td class=\"num\"><span class=\"{}\">{}</span> <small>/ {}</small>{marker}</td>",
            class.trim(),
            fmt_count(used),
            fmt_count(i64::from(limit)),
        );
    }
    let _ = write!(
        html,
        "<td class=\"num\">{}</td><td class=\"num\">{}</td><td class=\"num\">{}</td><td><details><summary>Edit</summary><form method=\"post\" action=\"/admin/users/{}/rate-limits\" style=\"display:grid;gap:.4rem;min-width:11rem\">",
        fmt_count(user.events_7d),
        fmt_count(user.saved_count),
        fmt_count(user.active_sources_count),
        user.user_id,
    );
    for (column, (_, custom)) in columns.iter().zip(user_caps(user)) {
        let _ = write!(
            html,
            "<label style=\"display:flex;justify-content:space-between;align-items:center;gap:.5rem;font-size:12px;color:var(--muted)\">{}<input type=\"number\" min=\"0\" max=\"{MAX_DAILY_CAP}\" name=\"{}\" value=\"{}\" placeholder=\"{}\"></label>",
            column.label,
            column.field,
            opt_i32_value(custom),
            column.global,
        );
    }
    html.push_str("<small>Leave blank to use the default.</small><button type=\"submit\">Save limits</button></form></details></td></tr>");
}

fn render_recent_activity_section(
    html: &mut String,
    snapshot: &AdminUsersSnapshot,
    query: &AdminUsersQuery,
    limit: i64,
) {
    let _ = write!(
        html,
        "<h2>Recent activity</h2>\
         <form class=\"filters\" method=\"get\" action=\"/admin/users\">\
         <label>User ID<input name=\"user_id\" value=\"{}\" inputmode=\"numeric\" size=\"6\" placeholder=\"Any\"></label>\
         <label>Event<input name=\"event_type\" value=\"{}\" placeholder=\"Any\"></label>\
         <label>Show<input type=\"number\" min=\"1\" max=\"500\" name=\"limit\" value=\"{limit}\"></label>\
         <button type=\"submit\">Apply filters</button><a class=\"button quiet\" href=\"/admin/users\">Clear</a>\
         </form>\
         <div class=\"table-wrap\"><table><thead><tr><th>When</th><th>User</th><th>Event</th><th>Resource</th><th>Detail</th></tr></thead><tbody>",
        escape_html(query.user_id.as_deref().unwrap_or("")),
        escape_html(query.event_type.as_deref().unwrap_or("")),
    );
    for event in &snapshot.recent_activity {
        let detail_text = match &event.detail {
            serde_json::Value::Object(map) if map.is_empty() => String::new(),
            serde_json::Value::Null => String::new(),
            detail => detail.to_string(),
        };
        let user = event
            .user_name
            .as_deref()
            .filter(|name| !name.trim().is_empty())
            .unwrap_or(&event.user_email);
        let _ = write!(
            html,
            "<tr><td class=\"nowrap\">{}</td><td><a href=\"/admin/users?user_id={}\">{}</a></td><td><a class=\"mono\" href=\"/admin/users?event_type={}\">{}</a></td><td class=\"mono\">{}</td><td class=\"mono clip\" title=\"{}\">{}</td></tr>",
            fmt_time(event.created_at),
            event.user_id,
            escape_html(user),
            utf8_percent_encode(&event.event_type, NON_ALPHANUMERIC),
            escape_html(&event.event_type),
            escape_html(event.resource_id.as_deref().unwrap_or("")),
            escape_html(&detail_text),
            escape_html(&detail_text),
        );
    }
    if snapshot.recent_activity.is_empty() {
        html.push_str(
            "<tr><td colspan=\"5\" class=\"empty\">No activity matches these filters.</td></tr>",
        );
    }
    html.push_str("</tbody></table></div>");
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
