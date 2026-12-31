use std::fmt::Write as _;

use chrono::{DateTime, Utc};

use crate::admin_api_keys::escape_html;

/// Admin sections in navigation order; one entry per top-level admin page.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum AdminSection {
    Dashboard,
    Users,
    Invites,
    Usage,
    Feedback,
    Evals,
    LanePreview,
    ApiKeys,
    Logs,
}

const SECTIONS: [(AdminSection, &str, &str); 9] = [
    (AdminSection::Dashboard, "/admin/", "Dashboard"),
    (AdminSection::Users, "/admin/users", "Users &amp; caps"),
    (AdminSection::Invites, "/admin/invites", "Invites"),
    (
        AdminSection::Usage,
        "/admin/vendor-usage",
        "Usage &amp; cost",
    ),
    (AdminSection::Feedback, "/admin/feedback", "Feedback"),
    (AdminSection::Evals, "/admin/evals/summaries", "Evals"),
    (
        AdminSection::LanePreview,
        "/admin/onboarding/lane-preview",
        "Lane preview",
    ),
    (AdminSection::ApiKeys, "/admin/api-keys", "API keys"),
    (AdminSection::Logs, "/admin/logs", "Logs"),
];

const STYLE: &str = r#"
:root{color-scheme:light dark;--ground:#F7F8FA;--surface:#FFFFFF;--raised:#F1F3F6;--ink:#14161A;--muted:#5B616B;--line:#E6E8EC;--accent:#1F3FBF;--danger:#8A2F3C;--ok:#1D6B4F;--warn:#7A4E00;--danger-tint:#F8ECEE;--ok-tint:#E9F4EF;--warn-tint:#FBF2E2}
@media (prefers-color-scheme:dark){:root{--ground:#0D0F12;--surface:#15181D;--raised:#1B1F25;--ink:#EEF0F3;--muted:#A3A9B3;--line:#22262D;--accent:#8FA8FF;--danger:#E39AA6;--ok:#7FCFAE;--warn:#E8BE72;--danger-tint:#2A1A1E;--ok-tint:#14251E;--warn-tint:#2A2214}}
*{box-sizing:border-box}
html{background:var(--ground)}
body{margin:0;font:14px/1.45 -apple-system,BlinkMacSystemFont,"Inter","Segoe UI",system-ui,sans-serif;color:var(--ink);font-variant-numeric:tabular-nums}
::selection{background:color-mix(in srgb,var(--accent) 25%,transparent)}
a{color:var(--accent);text-underline-offset:.18em}
:focus-visible{outline:2px solid var(--accent);outline-offset:2px;border-radius:3px}
.bar{position:sticky;top:0;z-index:5;display:flex;align-items:center;gap:1.25rem;padding:0 1.5rem;height:52px;background:var(--surface);border-bottom:1px solid var(--line)}
.brand{font-weight:650;letter-spacing:-.01em;color:var(--ink);text-decoration:none;white-space:nowrap}
.bar nav{display:flex;gap:.15rem;overflow-x:auto;flex:1;scrollbar-width:none}
.bar nav a{padding:.4rem .65rem;border-radius:6px;color:var(--muted);text-decoration:none;white-space:nowrap}
.bar nav a:hover{color:var(--ink);background:var(--raised)}
.bar nav a[aria-current=page]{color:var(--ink);background:var(--raised);box-shadow:inset 0 -2px 0 var(--accent)}
.bar form{margin:0}
main{max-width:1280px;margin:0 auto;padding:1.75rem 1.5rem 4rem}
h1{font-size:1.45rem;letter-spacing:-.015em;margin:0 0 .25rem}
h2{font-size:1rem;margin:2.25rem 0 .75rem}
h3{font-size:.95rem;margin:0 0 .5rem}
.lede{color:var(--muted);margin:0 0 1.5rem}
.head{display:flex;align-items:flex-end;justify-content:space-between;gap:1rem;flex-wrap:wrap;margin-bottom:1.25rem}
.head .lede{margin:0}
.muted,small{color:var(--muted)}
small{font-size:12px}
code,pre,.mono{font:12.5px/1.5 ui-monospace,"SF Mono",Menlo,monospace}
.stats{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(170px,100%),1fr));gap:.75rem;margin:0 0 1.5rem}
.stat{background:var(--surface);border:1px solid var(--line);border-radius:10px;padding:.85rem 1rem}
.stat b{display:block;font-size:clamp(1.15rem,4.2vw,1.55rem);overflow-wrap:anywhere;font-weight:600;letter-spacing:-.02em}
.stat span{color:var(--muted);font-size:12.5px}
.stat.alert b{color:var(--danger)}
.panel{background:var(--surface);border:1px solid var(--line);border-radius:10px;padding:1rem 1.1rem}
.grid2{display:grid;grid-template-columns:repeat(auto-fit,minmax(320px,1fr));gap:1rem}
.grid2 h2{margin-top:0}
.table-wrap{overflow-x:auto;background:var(--surface);border:1px solid var(--line);border-radius:10px}
table{border-collapse:collapse;width:100%}
th,td{text-align:left;padding:.55rem .75rem;border-bottom:1px solid var(--line);vertical-align:top}
tbody tr:last-child td{border-bottom:0}
tbody tr:hover{background:color-mix(in srgb,var(--raised) 60%,transparent)}
th{font-size:12px;font-weight:600;color:var(--muted);background:var(--surface);position:sticky;top:0}
td.num,th.num{text-align:right;white-space:nowrap}
td.nowrap{white-space:nowrap}
.pill{display:inline-block;padding:.05rem .5rem;border-radius:999px;font-size:12px;background:var(--raised);color:var(--muted);white-space:nowrap}
.pill.ok{background:var(--ok-tint);color:var(--ok)}
.pill.warn{background:var(--warn-tint);color:var(--warn)}
.pill.bad{background:var(--danger-tint);color:var(--danger)}
.over{color:var(--danger);font-weight:600}
.near{color:var(--warn);font-weight:600}
.seg{display:inline-flex;border:1px solid var(--line);border-radius:8px;overflow:hidden;background:var(--surface)}
.seg a{padding:.35rem .75rem;color:var(--muted);text-decoration:none;border-left:1px solid var(--line)}
.seg a:first-child{border-left:0}
.seg a[aria-current=true]{background:var(--raised);color:var(--ink);font-weight:600}
form.filters{display:flex;flex-wrap:wrap;align-items:flex-end;gap:.6rem;margin:0 0 1rem}
form.filters label,form.inline label{display:flex;flex-direction:column;gap:.2rem;font-size:12px;color:var(--muted)}
form.inline{display:flex;flex-wrap:wrap;align-items:flex-end;gap:.75rem}
input,select,textarea{font:inherit;color:var(--ink);background:var(--surface);border:1px solid var(--line);border-radius:7px;padding:.4rem .55rem;min-height:34px}
input[type=number]{width:7rem;text-align:right}
input[type=checkbox]{min-height:0;width:16px;height:16px;padding:0;margin:0;accent-color:var(--accent)}
fieldset.checks{border:0;margin:0;padding:0;display:flex;flex-wrap:wrap;gap:.4rem 1.25rem}
fieldset.checks legend{font-weight:600;padding:0;margin-bottom:.45rem}
fieldset.checks label{display:inline-flex;align-items:center;gap:.45rem}
label.field{display:flex;flex-direction:column;gap:.2rem;font-size:12px;color:var(--muted)}
button:disabled{opacity:.6;cursor:progress}
input::placeholder{color:var(--muted)}
button,.button{font:inherit;font-weight:550;cursor:pointer;border-radius:7px;padding:.4rem .85rem;min-height:34px;border:1px solid var(--accent);background:var(--accent);color:var(--surface);text-decoration:none;display:inline-flex;align-items:center}
button.quiet,.button.quiet{background:var(--surface);color:var(--ink);border-color:var(--line)}
button.danger{background:var(--surface);color:var(--danger);border-color:color-mix(in srgb,var(--danger) 40%,var(--line))}
button:hover{filter:brightness(1.07)}
details>summary{cursor:pointer;color:var(--accent);list-style:none;white-space:nowrap}
details>summary::-webkit-details-marker{display:none}
details[open]>summary{margin-bottom:.5rem}
.notice{border:1px solid color-mix(in srgb,var(--ok) 35%,var(--line));background:var(--ok-tint);color:var(--ink);border-radius:10px;padding:.75rem 1rem;margin:0 0 1.25rem}
.notice.bad{border-color:color-mix(in srgb,var(--danger) 35%,var(--line));background:var(--danger-tint)}
pre{white-space:pre-wrap;overflow-wrap:anywhere;margin:0}
pre.block{background:var(--surface);border:1px solid var(--line);border-radius:10px;padding:1rem;max-height:75vh;overflow:auto}
.clip{max-width:46ch;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.empty{color:var(--muted);padding:1.25rem;text-align:center}
.hidden{display:none}
.login{max-width:380px;margin:12vh auto 0;background:var(--surface);border:1px solid var(--line);border-radius:12px;padding:1.75rem}
.login label{display:flex;flex-direction:column;gap:.3rem;margin:1rem 0;font-size:12.5px;color:var(--muted)}
.login input{width:100%}
.login button{width:100%;justify-content:center}
#error-message{color:var(--danger);margin:.5rem 0}
@media (max-width:720px){.bar{padding:0 .75rem;gap:.5rem}.brand{display:none}main{padding:1.25rem .9rem 3rem}}
"#;

/// Opens an admin HTML document: head, shared styles and, for signed-in pages, the
/// navigation bar. Callers append `<main>…</main>` and then [`ADMIN_CLOSE`].
pub(super) fn admin_shell(title: &str, active: Option<AdminSection>) -> String {
    let mut html = format!(
        "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><meta name=\"robots\" content=\"noindex,nofollow,noarchive\"><title>{} · Newsbuddy admin</title><style>{STYLE}</style></head><body>",
        escape_html(title)
    );
    if let Some(active) = active {
        html.push_str("<header class=\"bar\"><a class=\"brand\" href=\"/admin/\">Newsbuddy admin</a><nav aria-label=\"Admin sections\">");
        for (section, href, label) in SECTIONS {
            let current = if section == active {
                " aria-current=\"page\""
            } else {
                ""
            };
            let _ = write!(html, "<a href=\"{href}\"{current}>{label}</a>");
        }
        html.push_str("</nav><form method=\"post\" action=\"/auth/admin/logout\"><button class=\"quiet\" type=\"submit\">Sign out</button></form></header>");
    }
    html
}

pub(super) const ADMIN_CLOSE: &str = "</body></html>";

/// `1234567` → `1,234,567`.
pub(super) fn fmt_count(value: i64) -> String {
    let digits = value.unsigned_abs().to_string();
    let mut grouped = String::with_capacity(digits.len() + digits.len() / 3 + 1);
    if value < 0 {
        grouped.push('-');
    }
    for (index, digit) in digits.chars().enumerate() {
        if index > 0 && (digits.len() - index).is_multiple_of(3) {
            grouped.push(',');
        }
        grouped.push(digit);
    }
    grouped
}

/// Dollar amounts at a precision that suits their size, so cents and fractions of a
/// cent both stay readable.
pub(super) fn fmt_usd(value: f64) -> String {
    let magnitude = value.abs();
    if magnitude >= 100.0 {
        format!("${value:.0}")
    } else if magnitude >= 1.0 || magnitude == 0.0 {
        format!("${value:.2}")
    } else if magnitude >= 0.01 {
        format!("${value:.3}")
    } else {
        format!("${value:.5}")
    }
}

/// An absolute UTC time with a relative hint, as `<time>` so the full value is one hover away.
pub(super) fn fmt_time(value: DateTime<Utc>) -> String {
    fmt_time_at(value, Utc::now())
}

fn fmt_time_at(value: DateTime<Utc>, now: DateTime<Utc>) -> String {
    let age = now - value;
    let relative = if age.num_seconds() < 0 {
        String::new()
    } else if age.num_minutes() < 1 {
        "just now".to_owned()
    } else if age.num_hours() < 1 {
        format!("{}m ago", age.num_minutes())
    } else if age.num_days() < 1 {
        format!("{}h ago", age.num_hours())
    } else if age.num_days() < 30 {
        format!("{}d ago", age.num_days())
    } else {
        String::new()
    };
    let absolute = value.format("%b %-d, %H:%M");
    let hint = if relative.is_empty() {
        String::new()
    } else {
        format!(" <small>{relative}</small>")
    };
    format!(
        "<time datetime=\"{}\" title=\"{} UTC\">{absolute}</time>{hint}",
        value.to_rfc3339(),
        value.format("%Y-%m-%d %H:%M:%S")
    )
}

#[cfg(test)]
mod tests {
    use chrono::{Duration, TimeZone};

    use super::*;

    #[test]
    fn counts_group_thousands() {
        assert_eq!(fmt_count(0), "0");
        assert_eq!(fmt_count(999), "999");
        assert_eq!(fmt_count(1_000), "1,000");
        assert_eq!(fmt_count(1_532_600_067), "1,532,600,067");
        assert_eq!(fmt_count(-45_000), "-45,000");
    }

    #[test]
    fn dollars_keep_small_amounts_readable() {
        assert_eq!(fmt_usd(566.456_407), "$566");
        assert_eq!(fmt_usd(6.690_914), "$6.69");
        assert_eq!(fmt_usd(0.0), "$0.00");
        assert_eq!(fmt_usd(0.020_336), "$0.020");
        assert_eq!(fmt_usd(0.000_763), "$0.00076");
    }

    #[test]
    fn times_show_absolute_utc_with_relative_hint() {
        let now = Utc.with_ymd_and_hms(2026, 12, 30, 6, 0, 0).unwrap();
        let html = fmt_time_at(now - Duration::minutes(32), now);
        assert!(html.contains(">Dec 30, 05:28</time>"));
        assert!(html.contains("32m ago"));
        assert!(html.contains("title=\"2026-12-30 05:28:00 UTC\""));
        assert!(!fmt_time_at(now - Duration::days(90), now).contains("ago"));
    }

    #[test]
    fn navigation_marks_only_the_active_section() {
        let html = admin_shell("Users", Some(AdminSection::Users));
        assert_eq!(html.matches("aria-current=\"page\"").count(), 1);
        assert!(html.contains("<a href=\"/admin/users\" aria-current=\"page\">"));
        assert!(html.contains("action=\"/auth/admin/logout\""));
        assert!(!admin_shell("Login", None).contains("<nav"));
    }
}
