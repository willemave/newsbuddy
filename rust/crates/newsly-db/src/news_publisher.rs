//! Shared publisher display, normalized outlet key, and canonical URL helpers for News.

use serde_json::Value;

const AGGREGATOR_KEYS: &[&str] = &[
    "hackernews",
    "hn",
    "hacker news",
    "techmeme",
    "memeorandum",
    "mediagazer",
    "finurls",
    "reddit",
    "brutalist",
    "arxiv",
    "hfpapers",
    "hugging face papers",
    "huggingface",
];

const AGGREGATOR_HOSTS: &[&str] = &[
    "news.ycombinator.com",
    "reddit.com",
    "old.reddit.com",
    "techmeme.com",
    "memeorandum.com",
    "mediagazer.com",
    "finurls.com",
    "brutalist.report",
];

/// Resolves a News item's display publisher strictly from publication/site metadata,
/// cleaned article domain, or non-aggregator source label. Returns `None` when absent
/// (e.g., Ask HN / self-posts) so clients can fall back to the aggregator name cleanly.
pub fn resolve_news_publisher(
    raw_metadata: &Value,
    article_domain: Option<&str>,
    source_label: Option<&str>,
    article_url: Option<&str>,
    canonical_story_url: Option<&str>,
) -> Option<String> {
    if let Some(meta) = raw_metadata.as_object()
        && let Some(article) = meta.get("article").and_then(Value::as_object)
    {
        for key in ["site_name", "publisher", "source"] {
            if let Some(name) = article
                .get(key)
                .and_then(Value::as_str)
                .and_then(clean_non_aggregator)
            {
                return Some(name);
            }
        }
    }
    if let Some(domain) = article_domain
        .and_then(clean_domain)
        .filter(|domain| !is_aggregator_host(domain))
    {
        return Some(domain);
    }
    for url in [article_url, canonical_story_url].into_iter().flatten() {
        if let Some(host) = extract_clean_host(url).filter(|host| !is_aggregator_host(host)) {
            return Some(host);
        }
    }
    source_label.and_then(clean_non_aggregator)
}

/// Normalized outlet identity used to count distinct publishers and choose related headlines
/// from outlets distinct from the lead.
pub fn normalized_publisher_key(
    raw_metadata: &Value,
    article_domain: Option<&str>,
    source_label: Option<&str>,
    platform: Option<&str>,
    article_url: Option<&str>,
    canonical_story_url: Option<&str>,
) -> String {
    if let Some(domain) = article_domain
        .and_then(clean_domain)
        .filter(|domain| !is_aggregator_host(domain))
    {
        return domain;
    }
    for url in [article_url, canonical_story_url].into_iter().flatten() {
        if let Some(host) = extract_clean_host(url).filter(|host| !is_aggregator_host(host)) {
            return host;
        }
    }
    if let Some(publisher) = resolve_news_publisher(
        raw_metadata,
        article_domain,
        source_label,
        article_url,
        canonical_story_url,
    ) {
        return publisher.to_ascii_lowercase();
    }
    platform
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map_or_else(|| "unknown".to_owned(), str::to_ascii_lowercase)
}

/// Normalized host key for per-site favicon caching, shared between News ingestion,
/// scheduler backfill, worker resolution, and Briefing API reads.
///
/// Strips `www.`, `m.`, `mobile.`, and `amp.`, excludes aggregator hosts (so Ask HN /
/// self-posts keep their aggregator monogram), and rejects IP literals or malformed hosts.
pub fn resolve_favicon_host(
    article_domain: Option<&str>,
    article_url: Option<&str>,
    canonical_story_url: Option<&str>,
) -> Option<String> {
    if let Some(domain) = article_domain
        .and_then(clean_favicon_host)
        .filter(|host| !is_aggregator_host(host))
    {
        return Some(domain);
    }
    for url in [article_url, canonical_story_url].into_iter().flatten() {
        if let Some(host) = extract_clean_host(url)
            .and_then(|value| clean_favicon_host(&value))
            .filter(|host| !is_aggregator_host(host))
        {
            return Some(host);
        }
    }
    None
}

/// Validates and normalizes an explicit host string for favicon lookup or queue payloads.
pub fn normalize_favicon_host(raw: &str) -> Option<String> {
    clean_favicon_host(raw).filter(|host| !is_aggregator_host(host))
}

/// Canonical URL key for deduplicating the same article relayed across aggregators.
pub fn canonical_article_url_key(
    article_url: Option<&str>,
    canonical_story_url: Option<&str>,
    canonical_item_url: Option<&str>,
) -> Option<String> {
    let raw = article_url
        .or(canonical_story_url)
        .or(canonical_item_url)
        .map(str::trim)
        .filter(|value| !value.is_empty())?;
    let Ok(mut parsed) = url::Url::parse(raw) else {
        return Some(raw.trim_end_matches('/').to_ascii_lowercase());
    };
    parsed.set_fragment(None);
    let kept_pairs: Vec<(String, String)> = parsed
        .query_pairs()
        .filter(|(key, _)| {
            let lower = key.to_ascii_lowercase();
            !lower.starts_with("utm_")
                && !matches!(lower.as_str(), "fbclid" | "gclid" | "mc_cid" | "mc_eid")
        })
        .map(|(k, v)| (k.into_owned(), v.into_owned()))
        .collect();
    if kept_pairs.is_empty() {
        parsed.set_query(None);
    } else {
        parsed.query_pairs_mut().clear().extend_pairs(kept_pairs);
    }
    let host = parsed
        .host_str()
        .map(strip_host_prefixes)
        .unwrap_or_default();
    let path = parsed.path().trim_end_matches('/');
    let query = parsed.query().map(|q| format!("?{q}")).unwrap_or_default();
    Some(format!("{host}{path}{query}"))
}

fn clean_non_aggregator(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    let lower = trimmed.to_ascii_lowercase();
    if AGGREGATOR_KEYS.contains(&lower.as_str()) || is_aggregator_host(&strip_host_prefixes(&lower))
    {
        return None;
    }
    Some(trimmed.to_owned())
}

fn clean_domain(raw: &str) -> Option<String> {
    let trimmed = raw.trim().to_ascii_lowercase();
    let stripped = strip_host_prefixes(&trimmed);
    (!stripped.is_empty()).then_some(stripped)
}

fn clean_favicon_host(raw: &str) -> Option<String> {
    let candidate = clean_domain(raw)?;
    let trimmed = candidate.trim_end_matches('.');
    if trimmed.is_empty()
        || trimmed.len() > 253
        || !trimmed.contains('.')
        || trimmed.starts_with('.')
        || trimmed.contains("..")
        || trimmed.parse::<std::net::IpAddr>().is_ok()
    {
        return None;
    }
    if trimmed.split('.').any(|label| {
        label.is_empty()
            || label.len() > 63
            || label.starts_with('-')
            || label.ends_with('-')
            || !label
                .bytes()
                .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'-')
    }) {
        return None;
    }
    Some(trimmed.to_owned())
}

fn extract_clean_host(raw_url: &str) -> Option<String> {
    let parsed = url::Url::parse(raw_url.trim()).ok()?;
    let host = parsed.host_str()?;
    clean_domain(host)
}

fn strip_host_prefixes(host: &str) -> String {
    let mut current = host.to_ascii_lowercase();
    loop {
        let next = ["www.", "m.", "mobile.", "amp."]
            .into_iter()
            .find_map(|prefix| current.strip_prefix(prefix));
        match next {
            Some(rest) => current = rest.to_owned(),
            None => return current,
        }
    }
}

fn is_aggregator_host(host: &str) -> bool {
    let cleaned = strip_host_prefixes(host);
    AGGREGATOR_HOSTS.contains(&cleaned.as_str())
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    #[test]
    fn publisher_prefers_metadata_then_clean_domain_and_omits_aggregators() {
        assert_eq!(
            resolve_news_publisher(
                &json!({"article": {"site_name": "The Verge"}}),
                Some("www.theverge.com"),
                Some("Techmeme"),
                Some("https://www.theverge.com/story"),
                None,
            ),
            Some("The Verge".to_owned())
        );
        assert_eq!(
            resolve_news_publisher(
                &json!({}),
                Some("www.nytimes.com"),
                Some("Memeorandum"),
                None,
                None,
            ),
            Some("nytimes.com".to_owned())
        );
    }

    #[test]
    fn favicon_host_normalizes_prefixes_and_excludes_aggregators_and_ips() {
        assert_eq!(
            resolve_favicon_host(
                Some("www.nytimes.com"),
                Some("https://www.nytimes.com/2026/12/21/story.html"),
                None,
            ),
            Some("nytimes.com".to_owned())
        );
        assert_eq!(
            resolve_favicon_host(None, Some("https://m.ft.com/content/123"), None),
            Some("ft.com".to_owned())
        );
        assert_eq!(
            resolve_favicon_host(
                Some("news.ycombinator.com"),
                Some("https://news.ycombinator.com/item?id=1"),
                None,
            ),
            None
        );
        assert_eq!(normalize_favicon_host("127.0.0.1"), None);
        assert_eq!(normalize_favicon_host("localhost"), None);
        assert_eq!(
            normalize_favicon_host("amp.theguardian.com"),
            Some("theguardian.com".to_owned())
        );
        assert_eq!(
            normalize_favicon_host("m.www.example.com"),
            Some("example.com".to_owned())
        );
        assert_eq!(
            normalize_favicon_host("www.amp.theguardian.com"),
            Some("theguardian.com".to_owned())
        );
        assert_eq!(
            resolve_news_publisher(
                &json!({}),
                Some("news.ycombinator.com"),
                Some("Hacker News"),
                Some("https://news.ycombinator.com/item?id=1"),
                None,
            ),
            None
        );
        assert_eq!(
            resolve_news_publisher(
                &json!({"article": {"source": "techmeme.com"}}),
                Some("techmeme.com"),
                Some("Techmeme"),
                Some("https://www.techmeme.com/261124/p1"),
                None,
            ),
            None
        );
    }

    #[test]
    fn canonical_url_strips_tracking_and_www() {
        assert_eq!(
            canonical_article_url_key(
                Some("https://www.TheVerge.com/2026/story/?utm_source=hn&id=7#top"),
                None,
                None,
            ),
            Some("theverge.com/2026/story?id=7".to_owned())
        );
    }
}
