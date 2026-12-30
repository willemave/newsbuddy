use std::fmt::Write as _;

use axum::Router;
use axum::extract::{OriginalUri, Query, State};
use axum::http::HeaderMap;
use axum::response::{Html, IntoResponse, Response};
use axum::routing::get;
use chrono::{DateTime, Duration, NaiveDate, NaiveTime, Utc};
use newsly_db::{
    AdminDashboardSnapshot, AdminFeedbackRow, AdminProviderCostRow, AdminRecentFailureRow,
    AdminVendorUsageDailyRow, AdminVendorUsageFilter, AdminVendorUsageRow,
    AdminVendorUsageSnapshot, list_admin_feedback, load_admin_dashboard, load_admin_vendor_usage,
};
use percent_encoding::{NON_ALPHANUMERIC, utf8_percent_encode};
use serde::Deserialize;

use crate::admin_api_keys::{admin_login_redirect, escape_html, has_valid_admin_session};
use crate::admin_shell::{ADMIN_CLOSE, AdminSection, admin_shell, fmt_count, fmt_time, fmt_usd};
use crate::error::ApiError;
use crate::gateway::RouteOwnershipStamp;
use crate::write_support::internal_error;
use crate::{AppState, request_id_from_headers};

#[derive(Debug, Deserialize)]
pub(super) struct DashboardQuery {
    stats_range: Option<String>,
}

#[derive(Debug, Deserialize)]
pub(super) struct VendorUsageQuery {
    provider: Option<String>,
    model: Option<String>,
    feature: Option<String>,
    user_id: Option<String>,
    start_date: Option<String>,
    end_date: Option<String>,
    limit: Option<String>,
}

pub(super) fn router() -> Router<AppState> {
    Router::new()
        .route("/admin/", get(dashboard))
        .route("/admin/feedback", get(feedback))
        .route("/admin/vendor-usage", get(vendor_usage))
}

#[utoipa::path(
    get,
    path = "/admin/",
    operation_id = "adminDashboard",
    tag = "admin",
    params(
        ("stats_range" = Option<String>, Query, description = "24h, 7d, 30d, or all")
    ),
    responses(
        (status = 200, description = "Admin dashboard", content_type = "text/html", body = String),
        (status = 303, description = "Admin login required"),
        (status = 409, description = "Stale runtime owner", body = newsly_contracts::ErrorEnvelope),
        (status = 500, description = "Internal server error", body = newsly_contracts::ErrorEnvelope)
    )
)]
pub(super) async fn dashboard(
    State(state): State<AppState>,
    OriginalUri(uri): OriginalUri,
    headers: HeaderMap,
    _stamp: RouteOwnershipStamp,
    Query(query): Query<DashboardQuery>,
) -> Result<Response, ApiError> {
    if !has_valid_admin_session(&state, &headers) {
        return Ok(admin_login_redirect(uri.path()));
    }
    let request_id = request_id_from_headers(&headers);
    let (range, cutoff) = dashboard_cutoff(query.stats_range.as_deref());
    let snapshot = load_admin_dashboard(state.database.pool(), cutoff)
        .await
        .map_err(|error| internal_error(error, &request_id))?;
    Ok(Html(render_dashboard(&snapshot, range)).into_response())
}

#[utoipa::path(
    get,
    path = "/admin/feedback",
    operation_id = "adminFeedbackPage",
    tag = "admin",
    responses(
        (status = 200, description = "Recent user feedback", content_type = "text/html", body = String),
        (status = 303, description = "Admin login required"),
        (status = 409, description = "Stale runtime owner", body = newsly_contracts::ErrorEnvelope),
        (status = 500, description = "Internal server error", body = newsly_contracts::ErrorEnvelope)
    )
)]
pub(super) async fn feedback(
    State(state): State<AppState>,
    OriginalUri(uri): OriginalUri,
    headers: HeaderMap,
    _stamp: RouteOwnershipStamp,
) -> Result<Response, ApiError> {
    if !has_valid_admin_session(&state, &headers) {
        return Ok(admin_login_redirect(uri.path()));
    }
    let request_id = request_id_from_headers(&headers);
    let rows = list_admin_feedback(state.database.pool())
        .await
        .map_err(|error| internal_error(error, &request_id))?;
    Ok(Html(render_feedback(&rows)).into_response())
}

#[utoipa::path(
    get,
    path = "/admin/vendor-usage",
    operation_id = "vendorUsageDashboard",
    tag = "admin",
    params(
        ("provider" = Option<String>, Query),
        ("model" = Option<String>, Query),
        ("feature" = Option<String>, Query),
        ("user_id" = Option<String>, Query),
        ("start_date" = Option<String>, Query, description = "YYYY-MM-DD"),
        ("end_date" = Option<String>, Query, description = "YYYY-MM-DD"),
        ("limit" = Option<String>, Query)
    ),
    responses(
        (status = 200, description = "Vendor usage dashboard", content_type = "text/html", body = String),
        (status = 303, description = "Admin login required"),
        (status = 409, description = "Stale runtime owner", body = newsly_contracts::ErrorEnvelope),
        (status = 500, description = "Internal server error", body = newsly_contracts::ErrorEnvelope)
    )
)]
pub(super) async fn vendor_usage(
    State(state): State<AppState>,
    OriginalUri(uri): OriginalUri,
    headers: HeaderMap,
    _stamp: RouteOwnershipStamp,
    Query(query): Query<VendorUsageQuery>,
) -> Result<Response, ApiError> {
    if !has_valid_admin_session(&state, &headers) {
        return Ok(admin_login_redirect(uri.path()));
    }
    let request_id = request_id_from_headers(&headers);
    let filter = vendor_filter(&query);
    let snapshot = load_admin_vendor_usage(state.database.pool(), &filter)
        .await
        .map_err(|error| internal_error(error, &request_id))?;
    Ok(Html(render_vendor_usage(&snapshot, &query)).into_response())
}

fn dashboard_cutoff(value: Option<&str>) -> (&'static str, Option<DateTime<Utc>>) {
    match value {
        Some("7d") => ("7d", Some(Utc::now() - Duration::days(7))),
        Some("30d") => ("30d", Some(Utc::now() - Duration::days(30))),
        Some("all") => ("all", None),
        _ => ("24h", Some(Utc::now() - Duration::hours(24))),
    }
}

fn vendor_filter(query: &VendorUsageQuery) -> AdminVendorUsageFilter {
    AdminVendorUsageFilter {
        provider: clean(query.provider.as_deref()),
        model: clean(query.model.as_deref()),
        feature: clean(query.feature.as_deref()),
        user_id: query
            .user_id
            .as_deref()
            .and_then(|value| value.trim().parse().ok()),
        start_at: parse_date(query.start_date.as_deref(), false),
        end_at: parse_date(query.end_date.as_deref(), true),
        limit: query
            .limit
            .as_deref()
            .and_then(|value| value.trim().parse().ok())
            .unwrap_or(100),
    }
}

fn clean(value: Option<&str>) -> Option<String> {
    value
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_owned)
}

fn parse_date(value: Option<&str>, end_of_day: bool) -> Option<DateTime<Utc>> {
    let date = NaiveDate::parse_from_str(value?.trim(), "%Y-%m-%d").ok()?;
    let time = if end_of_day {
        NaiveTime::from_hms_nano_opt(23, 59, 59, 999_999_999)?
    } else {
        NaiveTime::MIN
    };
    Some(DateTime::from_naive_utc_and_offset(
        date.and_time(time),
        Utc,
    ))
}

/// One cost cell for the web UI. A total is only exact when every call is priced;
/// otherwise the priced subtotal is a lower bound and the unpriced count is shown.
struct CostCell {
    cost: Option<f64>,
    known_cost: f64,
    public_list_estimate: f64,
    provider_estimate: f64,
    non_billable_records: i64,
    unpriced_records: i64,
}

impl CostCell {
    fn amount(&self) -> String {
        match self.cost {
            Some(cost) => fmt_usd(cost),
            // Nothing priced yet: a "≥ $0.00" bound says nothing, so say unknown.
            None if self.known_cost == 0.0 => "Unknown".to_owned(),
            None => format!("≥ {}", fmt_usd(self.known_cost)),
        }
    }

    fn note(&self) -> String {
        if self.unpriced_records > 0 {
            format!("{} calls unpriced", fmt_count(self.unpriced_records))
        } else {
            String::new()
        }
    }

    fn title(&self) -> String {
        escape_html(&newsly_db::render_vendor_usage_cost(
            self.cost,
            self.known_cost,
            self.public_list_estimate,
            self.provider_estimate,
            self.non_billable_records,
            self.unpriced_records,
        ))
    }

    fn cell(&self) -> String {
        let note = self.note();
        let note = if note.is_empty() {
            String::new()
        } else {
            format!("<br><small>{note}</small>")
        };
        format!(
            "<td class=\"num\" title=\"{}\">{}{note}</td>",
            self.title(),
            self.amount()
        )
    }
}

macro_rules! cost_cell {
    ($row:expr) => {
        CostCell {
            cost: $row.cost_usd,
            known_cost: $row.known_cost_usd,
            public_list_estimate: $row.public_list_estimate_usd,
            provider_estimate: $row.provider_estimate_usd,
            non_billable_records: $row.non_billable_record_count,
            unpriced_records: $row.unpriced_call_count,
        }
    };
}

const DASHBOARD_RANGES: [(&str, &str); 4] = [
    ("24h", "24 hours"),
    ("7d", "7 days"),
    ("30d", "30 days"),
    ("all", "All time"),
];

/// Task statuses in lifecycle order; unknown statuses follow alphabetically.
const STATUS_ORDER: [&str; 4] = ["pending", "processing", "failed", "completed"];

fn render_dashboard(snapshot: &AdminDashboardSnapshot, range: &str) -> String {
    let mut html = admin_shell("Dashboard", Some(AdminSection::Dashboard));
    let total_content = snapshot
        .content_counts
        .iter()
        .map(|row| row.count)
        .sum::<i64>();
    let total_tasks = snapshot
        .task_counts
        .iter()
        .map(|row| row.count)
        .sum::<i64>();
    let range_label = DASHBOARD_RANGES
        .iter()
        .find(|(key, _)| *key == range)
        .map_or(range, |(_, label)| label);
    let spend = total_spend(&snapshot.provider_costs);
    let failures = snapshot.recent_failures.len();
    let failure_label = if failures >= 30 {
        "30+".to_owned()
    } else {
        failures.to_string()
    };

    html.push_str("<main><div class=\"head\"><div><h1>Dashboard</h1><p class=\"lede\">Counts for the selected window. Queue state, spend and failures use their own fixed windows.</p></div><div class=\"seg\" role=\"group\" aria-label=\"Window\">");
    for (key, label) in DASHBOARD_RANGES {
        let current = if key == range {
            " aria-current=\"true\""
        } else {
            ""
        };
        let _ = write!(html, "<a href=\"?stats_range={key}\"{current}>{label}</a>");
    }
    let _ = write!(
        html,
        "</div></div><section class=\"stats\">\
         <div class=\"stat\"><b>{}</b><span>Active users · {} onboarded</span></div>\
         <div class=\"stat\"><b>{}</b><span>Content added · {range_label}</span></div>\
         <div class=\"stat\"><b>{}</b><span>Tasks created · {range_label}</span></div>\
         <div class=\"stat{}\"><b>{failure_label}</b><span>Failed tasks · last 24 hours</span></div>\
         <div class=\"stat\" title=\"{}\"><b>{}</b><span>Provider spend · last 30 days{}</span></div>\
         </section>",
        fmt_count(snapshot.user_stats.active_users),
        fmt_count(snapshot.user_stats.onboarding_completed),
        fmt_count(total_content),
        fmt_count(total_tasks),
        if failures > 0 { " alert" } else { "" },
        spend.title(),
        spend.amount(),
        if spend.unpriced_records > 0 {
            format!(" · {}", spend.note())
        } else {
            String::new()
        },
    );

    html.push_str("<div class=\"grid2\"><div><h2>Content by type</h2>");
    render_counts(
        &mut html,
        "Type",
        snapshot
            .content_counts
            .iter()
            .map(|row| (&row.label, row.count)),
    );
    html.push_str("</div><div><h2>Tasks by status</h2>");
    render_counts(
        &mut html,
        "Status",
        snapshot
            .task_counts
            .iter()
            .map(|row| (&row.label, row.count)),
    );
    html.push_str("</div></div>");

    render_queue_state(&mut html, snapshot);

    render_provider_costs(&mut html, &snapshot.provider_costs);
    render_recent_failures(&mut html, &snapshot.recent_failures);
    html.push_str("</main>");
    html.push_str(ADMIN_CLOSE);
    html
}

fn total_spend(rows: &[AdminProviderCostRow]) -> CostCell {
    rows.iter().fold(
        CostCell {
            cost: Some(0.0),
            known_cost: 0.0,
            public_list_estimate: 0.0,
            provider_estimate: 0.0,
            non_billable_records: 0,
            unpriced_records: 0,
        },
        |mut total, row| {
            total.cost = total.cost.zip(row.cost_usd).map(|(a, b)| a + b);
            total.known_cost += row.known_cost_usd;
            total.public_list_estimate += row.public_list_estimate_usd;
            total.provider_estimate += row.provider_estimate_usd;
            total.non_billable_records += row.non_billable_record_count;
            total.unpriced_records += row.unpriced_call_count;
            total
        },
    )
}

fn render_provider_costs(html: &mut String, rows: &[AdminProviderCostRow]) {
    html.push_str("<h2>Provider cost · last 30 days</h2><div class=\"table-wrap\"><table><thead><tr><th>Provider</th><th class=\"num\">Records</th><th class=\"num\">Requests</th><th class=\"num\">Cost</th></tr></thead><tbody>");
    for row in rows {
        let _ = write!(
            html,
            "<tr><td><a href=\"/admin/vendor-usage?provider={}\">{}</a></td><td class=\"num\">{}</td><td class=\"num\">{}</td>{}</tr>",
            utf8_percent_encode(&row.provider, NON_ALPHANUMERIC),
            escape_html(&row.provider),
            fmt_count(row.row_count),
            fmt_count(row.request_count),
            cost_cell!(row).cell(),
        );
    }
    if rows.is_empty() {
        html.push_str("<tr><td colspan=\"4\" class=\"empty\">No provider calls in the last 30 days.</td></tr>");
    }
    html.push_str("</tbody></table></div>");
}

fn render_recent_failures(html: &mut String, rows: &[AdminRecentFailureRow]) {
    html.push_str("<h2>Failed tasks · last 24 hours</h2><div class=\"table-wrap\"><table><thead><tr><th>When</th><th>Task</th><th>Queue</th><th>Error</th></tr></thead><tbody>");
    for row in rows {
        let message = row.error_message.as_deref().unwrap_or("No error message");
        let first_line = message.lines().next().unwrap_or_default();
        let detail = if message.trim() == first_line.trim() {
            format!("<span class=\"mono\">{}</span>", escape_html(first_line))
        } else {
            format!(
                "<details><summary class=\"mono\">{}</summary><pre>{}</pre></details>",
                escape_html(first_line),
                escape_html(message)
            )
        };
        let _ = write!(
            html,
            "<tr><td class=\"nowrap\">{}</td><td><span class=\"mono\">{}</span><br><small>#{}</small></td><td>{}</td><td>{detail}</td></tr>",
            fmt_time(row.created_at),
            escape_html(&row.task_type),
            row.id,
            escape_html(&row.queue_name),
        );
    }
    if rows.is_empty() {
        html.push_str(
            "<tr><td colspan=\"4\" class=\"empty\">No failed tasks in the last 24 hours.</td></tr>",
        );
    }
    html.push_str("</tbody></table></div>");
}

fn render_queue_state(html: &mut String, snapshot: &AdminDashboardSnapshot) {
    let mut statuses: Vec<&str> = Vec::new();
    for row in &snapshot.queue_counts {
        if !statuses.contains(&row.status.as_str()) {
            statuses.push(&row.status);
        }
    }
    statuses.sort_by_key(|status| {
        (
            STATUS_ORDER
                .iter()
                .position(|known| known == status)
                .unwrap_or(STATUS_ORDER.len()),
            *status,
        )
    });
    let mut queues: Vec<&str> = Vec::new();
    for row in &snapshot.queue_counts {
        if !queues.contains(&row.queue_name.as_str()) {
            queues.push(&row.queue_name);
        }
    }
    queues.sort_unstable();

    html.push_str(
        "<h2>Queues · all time</h2><div class=\"table-wrap\"><table><thead><tr><th>Queue</th>",
    );
    for status in &statuses {
        let _ = write!(html, "<th class=\"num\">{}</th>", escape_html(status));
    }
    html.push_str("</tr></thead><tbody>");
    for queue in &queues {
        let _ = write!(html, "<tr><td>{}</td>", escape_html(queue));
        for status in &statuses {
            let count = snapshot
                .queue_counts
                .iter()
                .find(|row| row.queue_name == *queue && row.status == *status)
                .map_or(0, |row| row.count);
            let class = match (*status, count) {
                (_, 0) => " muted",
                ("failed", _) => " over",
                ("pending" | "processing", _) => " near",
                _ => "",
            };
            let _ = write!(html, "<td class=\"num{class}\">{}</td>", fmt_count(count));
        }
        html.push_str("</tr>");
    }
    if queues.is_empty() {
        html.push_str("<tr><td class=\"empty\">No tasks yet.</td></tr>");
    }
    html.push_str("</tbody></table></div>");
}

fn render_counts<'a>(
    html: &mut String,
    label: &str,
    rows: impl Iterator<Item = (&'a String, i64)>,
) {
    let _ = write!(
        html,
        "<div class=\"table-wrap\"><table><thead><tr><th>{label}</th><th class=\"num\">Count</th></tr></thead><tbody>"
    );
    let mut empty = true;
    for (label, count) in rows {
        empty = false;
        let _ = write!(
            html,
            "<tr><td>{}</td><td class=\"num\">{}</td></tr>",
            escape_html(label),
            fmt_count(count)
        );
    }
    if empty {
        html.push_str("<tr><td colspan=\"2\" class=\"empty\">Nothing in this window.</td></tr>");
    }
    html.push_str("</tbody></table></div>");
}

fn render_feedback(rows: &[AdminFeedbackRow]) -> String {
    let mut html = admin_shell("Feedback", Some(AdminSection::Feedback));
    let _ = write!(
        html,
        "<main><div class=\"head\"><div><h1>Feedback</h1><p class=\"lede\">The newest {} messages people sent from the app.</p></div></div><div class=\"table-wrap\"><table><thead><tr><th>When</th><th>From</th><th>Message</th><th>App</th></tr></thead><tbody>",
        rows.len()
    );
    for row in rows {
        let name = row
            .full_name
            .as_deref()
            .filter(|name| !name.trim().is_empty())
            .or(row.email.as_deref())
            .unwrap_or("Unknown user");
        let _ = write!(
            html,
            "<tr><td class=\"nowrap\">{}</td><td><a href=\"/admin/users?user_id={}\">{}</a><br><small>#{}</small></td><td><pre>{}</pre></td><td><small>{} · {} · {}</small></td></tr>",
            fmt_time(row.created_at),
            row.user_id,
            escape_html(name),
            row.user_id,
            escape_html(&row.message),
            escape_html(&row.source),
            escape_html(row.platform.as_deref().unwrap_or("unknown platform")),
            escape_html(row.app_version.as_deref().unwrap_or("unknown version")),
        );
    }
    if rows.is_empty() {
        html.push_str("<tr><td colspan=\"4\" class=\"empty\">No feedback yet.</td></tr>");
    }
    html.push_str("</tbody></table></div></main>");
    html.push_str(ADMIN_CLOSE);
    html
}

fn render_vendor_usage(snapshot: &AdminVendorUsageSnapshot, query: &VendorUsageQuery) -> String {
    let mut html = admin_shell("Usage & cost", Some(AdminSection::Usage));
    let field = |value: &Option<String>| escape_html(value.as_deref().unwrap_or(""));
    let totals = &snapshot.totals;
    let total_cost = cost_cell!(totals);
    let _ = write!(
        html,
        "<main><div class=\"head\"><div><h1>Usage &amp; cost</h1><p class=\"lede\">Provider calls recorded by the backend. Filter to narrow every table below.</p></div></div>\
         <form class=\"filters\" method=\"get\">\
         <label>Provider<input name=\"provider\" value=\"{}\" placeholder=\"Any\"></label>\
         <label>Model<input name=\"model\" value=\"{}\" placeholder=\"Any\"></label>\
         <label>Feature<input name=\"feature\" value=\"{}\" placeholder=\"Any\"></label>\
         <label>User ID<input name=\"user_id\" value=\"{}\" inputmode=\"numeric\" size=\"6\" placeholder=\"Any\"></label>\
         <label>From<input name=\"start_date\" type=\"date\" value=\"{}\"></label>\
         <label>To<input name=\"end_date\" type=\"date\" value=\"{}\"></label>\
         <button type=\"submit\">Apply filters</button><a class=\"button quiet\" href=\"/admin/vendor-usage\">Clear</a></form>\
         <section class=\"stats\">\
         <div class=\"stat\" title=\"{}\"><b>{}</b><span>Cost{}</span></div>\
         <div class=\"stat\"><b>{}</b><span>Requests</span></div>\
         <div class=\"stat\"><b>{}</b><span>Tokens</span></div>\
         <div class=\"stat\"><b>{}</b><span>Records</span></div>\
         </section>",
        field(&query.provider),
        field(&query.model),
        field(&query.feature),
        field(&query.user_id),
        field(&query.start_date),
        field(&query.end_date),
        total_cost.title(),
        total_cost.amount(),
        if total_cost.unpriced_records > 0 {
            format!(" · {}", total_cost.note())
        } else {
            String::new()
        },
        fmt_count(totals.request_count),
        fmt_count(totals.total_tokens),
        fmt_count(totals.row_count),
    );

    render_daily_usage(&mut html, &snapshot.daily);
    render_usage_calls(&mut html, &snapshot.rows);
    html.push_str("</main>");
    html.push_str(ADMIN_CLOSE);
    html
}

fn render_daily_usage(html: &mut String, rows: &[AdminVendorUsageDailyRow]) {
    html.push_str("<h2>By day</h2><div class=\"table-wrap\"><table><thead><tr><th>Day (UTC)</th><th class=\"num\">Requests</th><th class=\"num\">Tokens</th><th class=\"num\">Records</th><th class=\"num\">Cost</th></tr></thead><tbody>");
    for row in rows {
        let _ = write!(
            html,
            "<tr><td class=\"nowrap\">{}</td><td class=\"num\">{}</td><td class=\"num\">{}</td><td class=\"num\">{}</td>{}</tr>",
            row.usage_day.format("%a %b %-d, %Y"),
            fmt_count(row.request_count),
            fmt_count(row.total_tokens),
            fmt_count(row.row_count),
            cost_cell!(row).cell(),
        );
    }
    if rows.is_empty() {
        html.push_str(
            "<tr><td colspan=\"5\" class=\"empty\">No usage matches these filters.</td></tr>",
        );
    }
    html.push_str("</tbody></table></div>");
}

fn render_usage_calls(html: &mut String, rows: &[AdminVendorUsageRow]) {
    let _ = write!(
        html,
        "<h2>Latest {} calls</h2><div class=\"table-wrap\"><table><thead><tr><th>When</th><th>Provider</th><th>Model</th><th>Feature</th><th>User</th><th class=\"num\">Tokens</th><th class=\"num\">Cost</th></tr></thead><tbody>",
        rows.len()
    );
    for row in rows {
        let user = row.user_id.map_or_else(
            || "<span class=\"muted\">—</span>".to_owned(),
            |id| {
                let label = row
                    .user_name
                    .as_deref()
                    .filter(|name| !name.trim().is_empty())
                    .or(row.user_email.as_deref())
                    .unwrap_or("Unknown user");
                format!(
                    "<a href=\"/admin/users?user_id={id}\">{}</a>",
                    escape_html(label)
                )
            },
        );
        let cost = row.cost_usd.map_or_else(
            || "<span class=\"pill warn\">unpriced</span>".to_owned(),
            |cost| {
                format!(
                    "{}<br><small>{}</small>",
                    fmt_usd(cost),
                    escape_html(
                        &row.cost_basis
                            .as_deref()
                            .unwrap_or("basis unknown")
                            .replace('_', " ")
                    )
                )
            },
        );
        let _ = write!(
            html,
            "<tr><td class=\"nowrap\">{}</td><td>{}</td><td class=\"mono clip\" title=\"{}\">{}</td><td>{}</td><td>{user}</td><td class=\"num\">{}</td><td class=\"num\">{cost}</td></tr>",
            fmt_time(row.created_at),
            escape_html(&row.provider),
            escape_html(&row.model),
            escape_html(&row.model),
            escape_html(&row.feature),
            row.total_tokens
                .map_or_else(|| "—".to_owned(), |tokens| fmt_count(i64::from(tokens))),
        );
    }
    if rows.is_empty() {
        html.push_str(
            "<tr><td colspan=\"7\" class=\"empty\">No calls match these filters.</td></tr>",
        );
    }
    html.push_str("</tbody></table></div>");
}

#[cfg(test)]
mod tests {
    use super::{dashboard_cutoff, parse_date};

    #[test]
    fn normalizes_dashboard_ranges_and_usage_dates() {
        assert_eq!(dashboard_cutoff(Some("bogus")).0, "24h");
        assert!(dashboard_cutoff(Some("all")).1.is_none());
        let end = parse_date(Some("2026-08-30"), true).unwrap();
        assert_eq!(end.date_naive().to_string(), "2026-08-30");
        assert_eq!(end.time().hour(), 23);
    }

    use chrono::Timelike as _;
}

#[cfg(test)]
mod usage_tests {
    use super::*;

    #[test]
    fn usage_page_labels_missing_costs_without_hiding_known_subtotals() {
        let snapshot = AdminVendorUsageSnapshot {
            rows: Vec::new(),
            daily: Vec::new(),
            totals: newsly_db::AdminVendorUsageTotals {
                row_count: 2,
                total_tokens: 0,
                request_count: 2,
                cost_usd: None,
                known_cost_usd: 0.25,
                public_list_estimate_usd: 0.20,
                provider_estimate_usd: 0.05,
                non_billable_record_count: 0,
                unpriced_call_count: 1,
            },
        };
        let query: VendorUsageQuery = serde_json::from_value(serde_json::json!({})).unwrap();
        let html = render_vendor_usage(&snapshot, &query);
        // Two calls but only one priced: the subtotal is a lower bound, never a total.
        assert!(html.contains("<b>≥ $0.250</b><span>Cost · 1 calls unpriced</span>"));
        assert!(!html.contains("<b>$0.250</b>"));
        assert!(html.contains("1 unpriced records"));
        let priced = CostCell {
            cost: Some(0.0),
            known_cost: 0.0,
            public_list_estimate: 0.0,
            provider_estimate: 0.0,
            non_billable_records: 1,
            unpriced_records: 0,
        };
        assert_eq!(priced.amount(), "$0.00");
        assert!(priced.note().is_empty());
    }
}
