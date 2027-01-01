use std::fmt::Write as _;

use axum::extract::rejection::PathRejection;
use axum::extract::{Form, FromRequest, OriginalUri, Path, State};
use axum::http::header::{COOKIE, LOCATION};
use axum::http::{HeaderMap, HeaderValue, StatusCode};
use axum::response::{Html, IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Router, body::Body, http::Request};
use newsly_db::{
    ApiKeySummaryProjection, ApiKeyTargetUser, create_api_key, ensure_system_admin_user,
    list_api_key_target_users, list_api_keys, revoke_api_key,
};
use secrecy::ExposeSecret as _;
use serde::Deserialize;
use utoipa::ToSchema;

use crate::admin_shell::{ADMIN_CLOSE, AdminSection, admin_shell, fmt_time};
use crate::error::ApiError;
use crate::gateway::RouteOwnershipStamp;
use crate::write_support::{internal_error, not_found};
use crate::{AppState, request_id_from_headers};

const ADMIN_SESSION_COOKIE: &str = "admin_session";

#[derive(Debug, Deserialize, ToSchema)]
#[schema(as = Body_adminApiKeysCreate)]
struct CreateApiKeyForm {
    user_id: i64,
}

pub(super) fn router() -> Router<AppState> {
    Router::new()
        .route("/admin/api-keys", get(api_keys_page))
        .route("/admin/api-keys/create", post(create_key))
        .route("/admin/api-keys/{api_key_id}/revoke", post(revoke_key))
}

#[utoipa::path(
    get,
    path = "/admin/api-keys",
    operation_id = "adminApiKeysPage",
    tag = "admin",
    responses(
        (status = 200, description = "Admin API-key page", content_type = "text/html", body = String),
        (status = 303, description = "Admin login required"),
        (status = 409, description = "Stale runtime owner", body = newsly_contracts::ErrorEnvelope),
        (status = 500, description = "Internal server error", body = newsly_contracts::ErrorEnvelope)
    )
)]
pub(super) async fn api_keys_page(
    State(state): State<AppState>,
    OriginalUri(uri): OriginalUri,
    headers: HeaderMap,
    _stamp: RouteOwnershipStamp,
) -> Result<Response, ApiError> {
    if !has_valid_admin_session(&state, &headers) {
        return Ok(admin_login_redirect(uri.path()));
    }
    let request_id = request_id_from_headers(&headers);

    let (users, keys) = tokio::try_join!(
        list_api_key_target_users(state.database.pool()),
        list_api_keys(state.database.pool(), None),
    )
    .map_err(|error| internal_error(error, &request_id))?;
    Ok(Html(render_api_keys_page(&users, &keys, None)).into_response())
}

#[utoipa::path(
    post,
    path = "/admin/api-keys/create",
    operation_id = "adminApiKeysCreate",
    tag = "admin",
    request_body(content = CreateApiKeyForm, content_type = "application/x-www-form-urlencoded"),
    responses(
        (status = 200, description = "API key created and revealed once", content_type = "text/html", body = String),
        (status = 303, description = "Admin login required"),
        (status = 403, description = "Invalid request origin", body = newsly_contracts::ErrorEnvelope),
        (status = 409, description = "Stale runtime owner", body = newsly_contracts::ErrorEnvelope),
        (status = 422, description = "Invalid form", body = newsly_contracts::ErrorEnvelope),
        (status = 500, description = "Internal server error", body = newsly_contracts::ErrorEnvelope)
    )
)]
pub(super) async fn create_key(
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
    let Form(form) = Form::<CreateApiKeyForm>::from_request(request, &state)
        .await
        .map_err(|rejection| form_validation_error(rejection.body_text(), &request_id))?;
    let user_id = form.user_id;

    let mut transaction =
        crate::write_support::begin_fenced(state.database.pool(), &stamp, &request_id).await?;
    let admin_user_id = ensure_system_admin_user(&mut transaction)
        .await
        .map_err(|error| internal_error(error, &request_id))?;
    let created = create_api_key(&mut transaction, user_id, Some(admin_user_id))
        .await
        .map_err(|error| internal_error(error, &request_id))?;
    crate::write_support::commit(transaction, &request_id).await?;

    let raw_key = created.raw_key.expose_secret().to_owned();
    let (users, keys) = tokio::try_join!(
        list_api_key_target_users(state.database.pool()),
        list_api_keys(state.database.pool(), None),
    )
    .map_err(|error| internal_error(error, &request_id))?;
    Ok(Html(render_api_keys_page(&users, &keys, Some(&raw_key))).into_response())
}

#[utoipa::path(
    post,
    path = "/admin/api-keys/{api_key_id}/revoke",
    operation_id = "adminApiKeysRevoke",
    tag = "admin",
    params(("api_key_id" = i64, Path, description = "API-key record id")),
    responses(
        (status = 303, description = "API key revoked or admin login required"),
        (status = 403, description = "Invalid request origin", body = newsly_contracts::ErrorEnvelope),
        (status = 404, description = "API key not found", body = newsly_contracts::ErrorEnvelope),
        (status = 409, description = "Stale runtime owner", body = newsly_contracts::ErrorEnvelope),
        (status = 422, description = "Invalid path", body = newsly_contracts::ErrorEnvelope),
        (status = 500, description = "Internal server error", body = newsly_contracts::ErrorEnvelope)
    )
)]
pub(super) async fn revoke_key(
    State(state): State<AppState>,
    OriginalUri(uri): OriginalUri,
    headers: HeaderMap,
    stamp: RouteOwnershipStamp,
    path: Result<Path<i64>, PathRejection>,
) -> Result<Response, ApiError> {
    if !has_valid_admin_session(&state, &headers) {
        return Ok(admin_login_redirect(uri.path()));
    }
    let request_id = request_id_from_headers(&headers);
    let Path(api_key_id) =
        path.map_err(|rejection| form_validation_error(rejection.body_text(), &request_id))?;

    let mut transaction =
        crate::write_support::begin_fenced(state.database.pool(), &stamp, &request_id).await?;
    let record = revoke_api_key(&mut transaction, api_key_id)
        .await
        .map_err(|error| internal_error(error, &request_id))?
        .ok_or_else(|| not_found("API key", &request_id))?;
    crate::write_support::commit(transaction, &request_id).await?;
    tracing::info!(api_key_id = record.id, "admin API key revoked");
    Ok(redirect("/admin/api-keys"))
}

pub(super) fn has_valid_admin_session(state: &AppState, headers: &HeaderMap) -> bool {
    admin_session_cookie(headers).is_some_and(|token| state.auth.is_valid_admin_session(token))
}

fn admin_session_cookie(headers: &HeaderMap) -> Option<&str> {
    headers
        .get_all(COOKIE)
        .iter()
        .filter_map(|header| header.to_str().ok())
        .flat_map(|header| header.split(';'))
        .filter_map(|cookie| cookie.trim().split_once('='))
        .filter_map(|(name, value)| {
            (name.trim() == ADMIN_SESSION_COOKIE)
                .then(|| value.trim().trim_matches('"'))
                .filter(|value| !value.is_empty())
        })
        .next_back()
}

pub(super) fn admin_login_redirect(path: &str) -> Response {
    redirect(&format!(
        "/auth/admin/login?next={}",
        percent_encode_path(path)
    ))
}

pub(super) fn redirect(location: &str) -> Response {
    let mut response = StatusCode::SEE_OTHER.into_response();
    let location = HeaderValue::from_str(location).expect("internal redirect location is valid");
    response.headers_mut().insert(LOCATION, location);
    response
}

fn percent_encode_path(path: &str) -> String {
    const PATH_SEGMENT: &percent_encoding::AsciiSet = &percent_encoding::NON_ALPHANUMERIC
        .remove(b'-')
        .remove(b'.')
        .remove(b'_')
        .remove(b'~');
    percent_encoding::utf8_percent_encode(path, PATH_SEGMENT).to_string()
}

fn form_validation_error(message: impl Into<String>, request_id: &str) -> ApiError {
    ApiError::new(
        StatusCode::UNPROCESSABLE_ENTITY,
        "validation_error",
        "Request validation failed",
        request_id.to_owned(),
    )
    .with_details(
        serde_json::json!({"errors": [{"message": message.into()}]})
            .as_object()
            .expect("validation details are an object")
            .clone(),
    )
}

fn render_api_keys_page(
    users: &[ApiKeyTargetUser],
    keys: &[ApiKeySummaryProjection],
    created: Option<&str>,
) -> String {
    let mut html = admin_shell("API keys", Some(AdminSection::ApiKeys));
    html.push_str("<main><div class=\"head\"><div><h1>API keys</h1><p class=\"lede\">Keys for the newsly CLI. Each key acts as the user it belongs to.</p></div></div>");
    if let Some(created) = created {
        let _ = write!(
            html,
            "<section class=\"notice\" role=\"status\"><h3>New key created</h3><p style=\"margin:.25rem 0 .5rem\">Copy it now. It won't be shown again.</p><pre class=\"block\">{}</pre></section>",
            escape_html(created)
        );
    }
    html.push_str("<form class=\"panel inline\" method=\"post\" action=\"/admin/api-keys/create\"><label for=\"user_id\">Create a key for<select id=\"user_id\" name=\"user_id\">");
    for user in users {
        let _ = write!(
            html,
            "<option value=\"{}\">{} (#{})</option>",
            user.id,
            escape_html(&user.email),
            user.id
        );
    }
    html.push_str("</select></label><button type=\"submit\">Create key</button></form><h2>Keys</h2><div class=\"table-wrap\"><table><thead><tr><th>Key</th><th>User</th><th>Created</th><th>Last used</th><th>Status</th><th></th></tr></thead><tbody>");
    for key in keys {
        let user = users
            .iter()
            .find(|user| user.id == key.user_id)
            .map_or_else(
                || format!("#{}", key.user_id),
                |user| format!("{} <small>#{}</small>", escape_html(&user.email), user.id),
            );
        let last_used = key
            .last_used_at
            .map_or_else(|| "<span class=\"muted\">never</span>".to_owned(), fmt_time);
        let (status, action) = match key.revoked_at {
            Some(revoked_at) => (
                format!(
                    "<span class=\"pill\">revoked</span> <small>{}</small>",
                    fmt_time(revoked_at)
                ),
                String::new(),
            ),
            None => (
                "<span class=\"pill ok\">active</span>".to_owned(),
                format!(
                    "<form method=\"post\" action=\"/admin/api-keys/{}/revoke\" onsubmit=\"return confirm('Revoke this key? The CLI using it will stop working.')\"><button class=\"danger\" type=\"submit\">Revoke</button></form>",
                    key.id
                ),
            ),
        };
        let _ = write!(
            html,
            "<tr><td><code>{}…</code> <small>#{}</small></td><td><a href=\"/admin/users?user_id={}\">{user}</a></td><td class=\"nowrap\">{}</td><td class=\"nowrap\">{last_used}</td><td>{status}</td><td>{action}</td></tr>",
            escape_html(&key.key_prefix),
            key.id,
            key.user_id,
            fmt_time(key.created_at),
        );
    }
    if keys.is_empty() {
        html.push_str("<tr><td colspan=\"6\" class=\"empty\">No API keys yet.</td></tr>");
    }
    html.push_str("</tbody></table></div></main>");
    html.push_str(ADMIN_CLOSE);
    html
}

pub(super) fn escape_html(value: &str) -> String {
    let mut escaped = String::with_capacity(value.len());
    for character in value.chars() {
        match character {
            '&' => escaped.push_str("&amp;"),
            '<' => escaped.push_str("&lt;"),
            '>' => escaped.push_str("&gt;"),
            '"' => escaped.push_str("&quot;"),
            '\'' => escaped.push_str("&#x27;"),
            _ => escaped.push(character),
        }
    }
    escaped
}

#[cfg(test)]
mod tests {
    use axum::http::{HeaderMap, HeaderValue, header::COOKIE};

    use super::{admin_session_cookie, escape_html, percent_encode_path};

    #[test]
    fn admin_cookie_and_redirect_encoding_preserve_the_installed_boundary() {
        let mut headers = HeaderMap::new();
        headers.insert(
            COOKIE,
            HeaderValue::from_static("other=x; admin_session=header.payload.signature"),
        );
        assert_eq!(
            admin_session_cookie(&headers),
            Some("header.payload.signature")
        );
        assert_eq!(
            percent_encode_path("/admin/api-keys/42/revoke"),
            "%2Fadmin%2Fapi-keys%2F42%2Frevoke"
        );
    }

    #[test]
    fn rendered_values_are_html_escaped() {
        assert_eq!(
            escape_html("<x a='b'>&\""),
            "&lt;x a=&#x27;b&#x27;&gt;&amp;&quot;"
        );
    }
}
