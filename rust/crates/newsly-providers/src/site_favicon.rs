//! SSRF-safe public favicon fetcher (direct site `<head>` / `/favicon.ico` + Google fallback).

use std::collections::HashSet;
use std::time::Duration;

use futures_util::StreamExt;
use reqwest::{Url, header};
use scraper::{Html, Selector};

use crate::public_http::send_public;
use crate::read_bounded_response_bytes;

const FAVICON_USER_AGENT: &str = "Newsly/1.0 (+https://news.willemsavenue.com)";
const HTML_TIMEOUT: Duration = Duration::from_secs(8);
const ICON_TIMEOUT: Duration = Duration::from_secs(6);
const CONNECT_TIMEOUT: Duration = Duration::from_secs(4);
const MAX_HTML_PREFIX_BYTES: usize = 512 * 1024;
const MAX_ICON_BYTES: usize = 512 * 1024;
const MAX_DIRECT_CANDIDATES: usize = 4;

/// A candidate icon URL extracted from a site's HTML `<head>`.
#[derive(Debug, Clone, PartialEq, Eq)]
struct CandidateIcon {
    url: String,
    score: i32,
}

/// Fetches candidate favicon byte payloads directly from `https://{host}/` (`<head>` icon links
/// plus `/favicon.ico`), ordered best-first for the caller to decode and validate.
pub async fn fetch_direct_favicon_candidates(host: &str) -> Vec<Vec<u8>> {
    let mut candidate_urls = Vec::new();
    let mut seen = HashSet::new();

    let homepage = format!("https://{host}/");
    if let Some((effective_url, html_prefix)) = fetch_html_head_prefix(&homepage).await {
        for candidate in extract_head_icon_candidates(&effective_url, &html_prefix) {
            if seen.insert(candidate.url.clone()) {
                candidate_urls.push(candidate.url);
            }
        }
        if let Ok(origin_ico) = effective_url.join("/favicon.ico") {
            let url = origin_ico.to_string();
            if seen.insert(url.clone()) {
                candidate_urls.push(url);
            }
        }
    }

    let root_ico = format!("https://{host}/favicon.ico");
    if seen.insert(root_ico.clone()) {
        candidate_urls.push(root_ico);
    }

    let mut payloads = Vec::new();
    for url in candidate_urls.into_iter().take(MAX_DIRECT_CANDIDATES) {
        if let Some(bytes) = fetch_icon_bytes(&url, false).await {
            payloads.push(bytes);
        }
    }
    payloads
}

/// Fetches a server-side fallback icon from Google's `s2/favicons` endpoint.
/// Rejects non-2xx responses (Google returns HTTP 404 with a default grey globe for unknown hosts).
pub async fn fetch_google_favicon_fallback(host: &str) -> Option<Vec<u8>> {
    let mut endpoint = Url::parse("https://www.google.com/s2/favicons").ok()?;
    endpoint
        .query_pairs_mut()
        .append_pair("domain", host)
        .append_pair("sz", "128");
    fetch_icon_bytes(endpoint.as_str(), true).await
}

async fn fetch_html_head_prefix(url: &str) -> Option<(Url, String)> {
    let outcome = tokio::time::timeout(
        HTML_TIMEOUT,
        send_public(
            url,
            HTML_TIMEOUT,
            CONNECT_TIMEOUT,
            FAVICON_USER_AGENT,
            Some("text/html,application/xhtml+xml;q=0.9,*/*;q=0.8"),
            4,
            false,
        ),
    )
    .await
    .ok()?
    .ok()?;
    if !outcome.response.status().is_success() {
        return None;
    }
    let effective = outcome.effective_url.as_url().clone();
    let bytes = read_head_prefix(outcome.response, MAX_HTML_PREFIX_BYTES).await?;
    Some((effective, String::from_utf8_lossy(&bytes).into_owned()))
}

async fn read_head_prefix(response: reqwest::Response, max_bytes: usize) -> Option<Vec<u8>> {
    let mut buffer = Vec::new();
    let mut stream = response.bytes_stream();
    let _ = tokio::time::timeout(HTML_TIMEOUT, async {
        while let Some(chunk) = stream.next().await {
            let Ok(chunk) = chunk else {
                break;
            };
            let remaining = max_bytes.saturating_sub(buffer.len());
            if remaining == 0 {
                break;
            }
            let take = chunk.len().min(remaining);
            buffer.extend_from_slice(&chunk[..take]);
            if contains_ascii_case_insensitive(&buffer, b"</head>") || buffer.len() >= max_bytes {
                break;
            }
        }
    })
    .await;
    (!buffer.is_empty()).then_some(buffer)
}

async fn fetch_icon_bytes(url: &str, https_only: bool) -> Option<Vec<u8>> {
    let outcome = tokio::time::timeout(
        ICON_TIMEOUT,
        send_public(
            url,
            ICON_TIMEOUT,
            CONNECT_TIMEOUT,
            FAVICON_USER_AGENT,
            Some("image/png,image/webp,image/x-icon,image/vnd.microsoft.icon,image/*;q=0.8,*/*;q=0.5"),
            3,
            https_only,
        ),
    )
    .await
    .ok()?
    .ok()?;
    if !outcome.response.status().is_success() {
        return None;
    }
    if let Some(content_type) = outcome
        .response
        .headers()
        .get(header::CONTENT_TYPE)
        .and_then(|value| value.to_str().ok())
    {
        let lower = content_type.to_ascii_lowercase();
        if lower.contains("svg")
            || lower.contains("text/html")
            || lower.contains("application/json")
        {
            return None;
        }
    }
    let bytes = tokio::time::timeout(
        ICON_TIMEOUT,
        read_bounded_response_bytes(outcome.response, MAX_ICON_BYTES),
    )
    .await
    .ok()?
    .ok()?;
    (!bytes.is_empty()).then_some(bytes)
}

fn extract_head_icon_candidates(base_url: &Url, html: &str) -> Vec<CandidateIcon> {
    let document = Html::parse_document(html);
    let Ok(selector) = Selector::parse("link[href]") else {
        return Vec::new();
    };
    let mut candidates = Vec::new();
    for element in document.select(&selector) {
        let Some(rel_raw) = element.value().attr("rel") else {
            continue;
        };
        let rel_tokens: Vec<String> = rel_raw
            .split_whitespace()
            .map(str::to_ascii_lowercase)
            .collect();
        let is_apple_touch = rel_tokens
            .iter()
            .any(|token| token == "apple-touch-icon" || token == "apple-touch-icon-precomposed");
        let is_icon = rel_tokens.iter().any(|token| token == "icon");
        if (!is_apple_touch && !is_icon) || rel_tokens.iter().any(|token| token == "mask-icon") {
            continue;
        }
        let Some(href_raw) = element.value().attr("href").map(str::trim) else {
            continue;
        };
        if href_raw.is_empty()
            || href_raw.starts_with("data:")
            || href_raw.starts_with("javascript:")
        {
            continue;
        }
        let Ok(resolved) = base_url.join(href_raw) else {
            continue;
        };
        if !matches!(resolved.scheme(), "http" | "https") {
            continue;
        }
        let path_ext = std::path::Path::new(resolved.path())
            .extension()
            .and_then(|value| value.to_str());
        let type_lower = element
            .value()
            .attr("type")
            .unwrap_or_default()
            .to_ascii_lowercase();
        if path_ext.is_some_and(|ext| ext.eq_ignore_ascii_case("svg")) || type_lower.contains("svg")
        {
            continue;
        }

        let size_px = element
            .value()
            .attr("sizes")
            .and_then(parse_max_icon_size)
            .unwrap_or(0);
        let mut score = if is_apple_touch { 400 } else { 200 };
        score += match size_px {
            64..=256 => 180,
            32..=63 => 140,
            257..=1024 => 120,
            1..=31 => -40,
            _ => 40,
        };
        if path_ext.is_some_and(|ext| ext.eq_ignore_ascii_case("png")) || type_lower.contains("png")
        {
            score += 30;
        } else if path_ext.is_some_and(|ext| ext.eq_ignore_ascii_case("webp"))
            || type_lower.contains("webp")
        {
            score += 20;
        }
        candidates.push(CandidateIcon {
            url: resolved.to_string(),
            score,
        });
    }
    candidates.sort_by(|left, right| right.score.cmp(&left.score));
    candidates
}

fn parse_max_icon_size(raw: &str) -> Option<u32> {
    raw.split_whitespace()
        .filter_map(|token| {
            let (w, h) = token
                .to_ascii_lowercase()
                .split_once('x')
                .map(|(a, b)| (a.parse::<u32>().ok(), b.parse::<u32>().ok()))?;
            Some(w?.min(h?))
        })
        .max()
}

fn contains_ascii_case_insensitive(haystack: &[u8], needle: &[u8]) -> bool {
    if needle.is_empty() || haystack.len() < needle.len() {
        return false;
    }
    haystack
        .windows(needle.len())
        .any(|window| window.eq_ignore_ascii_case(needle))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extracts_ranked_head_icons_and_skips_svg_mask_and_data_uris() {
        let base = Url::parse("https://example.com/section/page").unwrap();
        let html = r##"
            <html><head>
                <link rel="mask-icon" href="/safari-pinned.svg" color="#000">
                <link rel="icon" type="image/svg+xml" href="/logo.svg">
                <link rel="icon" href="data:image/png;base64,AAAA">
                <link rel="icon" sizes="16x16" href="/small.png">
                <link rel="shortcut icon" sizes="48x48" href="../med.ico">
                <link rel="apple-touch-icon" sizes="180x180" href="/apple-180.png">
            </head><body></body></html>
        "##;
        let ranked = extract_head_icon_candidates(&base, html);
        let urls: Vec<&str> = ranked.iter().map(|item| item.url.as_str()).collect();
        assert_eq!(
            urls,
            vec![
                "https://example.com/apple-180.png",
                "https://example.com/med.ico",
                "https://example.com/small.png",
            ]
        );
    }
}
