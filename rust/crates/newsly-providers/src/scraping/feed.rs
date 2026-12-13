use std::collections::{BTreeMap, BTreeSet};

use reqwest::Url;
use serde_json::json;

use crate::feed_validation::entry_audio_url;

use super::{
    FeedScrapeTarget, ScrapeGateway, ScrapeGatewayError, ScrapeProviderOutcome, ScrapedContentItem,
    ScrapedItem, clean, domain_of, entry_html_url, normalize_http_url,
};

mod podcast;

use podcast::{PodcastEntryMetadata, podcast_entry_metadata};

struct FeedMetadata {
    title: Option<String>,
    author: Option<String>,
    description: Option<String>,
}

impl FeedScrapeTarget {
    pub fn content_type(&self) -> &'static str {
        if self.scraper_type == "podcast_rss" {
            "podcast"
        } else {
            "article"
        }
    }
}

/// Ordered candidates and diagnostics. A scheduled poll only sees entries before
/// the first known URL, including only diagnostics that precede that entry.
#[derive(Debug)]
pub struct FeedHead {
    entries: Vec<Result<Box<ScrapedContentItem>, String>>,
}

impl FeedHead {
    pub fn candidate_urls(&self) -> Vec<&str> {
        self.entries
            .iter()
            .filter_map(|entry| entry.as_ref().ok().map(|item| item.url.as_str()))
            .collect()
    }

    pub fn before_first_known(self, known: &BTreeSet<String>) -> ScrapeProviderOutcome {
        let mut items = Vec::new();
        let mut errors = Vec::new();
        for entry in self.entries {
            match entry {
                Ok(item) if known.contains(&item.url) => break,
                Ok(item) => items.push(ScrapedItem::Content(item)),
                Err(error) => errors.push(error),
            }
        }
        ScrapeProviderOutcome::new(items, errors)
    }
}

impl ScrapeGateway {
    /// Fetches a bounded head for a scheduled poll. Only explicit catch-up can skip past a known URL.
    ///
    /// # Errors
    /// Returns an error if the public feed cannot be fetched or parsed.
    pub async fn fetch_feed_head(
        &self,
        target: &FeedScrapeTarget,
    ) -> Result<FeedHead, ScrapeGatewayError> {
        let document = self.fetch_public_document(&target.feed_url, None).await?;
        normalize_feed_document_at(
            target,
            &document.body,
            document.effective_url.as_str(),
            &BTreeSet::new(),
        )
    }

    /// # Errors
    /// Returns an error if the public feed cannot be fetched or parsed.
    pub async fn fetch_feed_backfill(
        &self,
        target: &FeedScrapeTarget,
        known: &BTreeSet<String>,
    ) -> Result<ScrapeProviderOutcome, ScrapeGatewayError> {
        let document = self.fetch_public_document(&target.feed_url, None).await?;
        normalize_feed_backfill(
            target,
            &document.body,
            document.effective_url.as_str(),
            known,
        )
    }
}

/// Normalize feed bytes for a scheduled poll without performing network I/O.
///
/// # Errors
/// Returns a feed error for invalid RSS or Atom.
pub fn normalize_feed_head(
    target: &FeedScrapeTarget,
    bytes: &[u8],
) -> Result<FeedHead, ScrapeGatewayError> {
    normalize_feed_document_at(target, bytes, &target.feed_url, &BTreeSet::new())
}

pub(super) fn normalize_feed_backfill(
    target: &FeedScrapeTarget,
    bytes: &[u8],
    base_url: &str,
    known: &BTreeSet<String>,
) -> Result<ScrapeProviderOutcome, ScrapeGatewayError> {
    let entries = normalize_feed_document_at(target, bytes, base_url, known)?;
    Ok(entries.before_first_known(&BTreeSet::new()))
}

pub(super) fn normalize_feed_document_at(
    target: &FeedScrapeTarget,
    bytes: &[u8],
    base_url: &str,
    skip: &BTreeSet<String>,
) -> Result<FeedHead, ScrapeGatewayError> {
    let feed = crate::feed_document::parse(bytes, base_url).map_err(ScrapeGatewayError::Feed)?;
    let feed_urls = [base_url, target.feed_url.as_str()]
        .into_iter()
        .filter_map(normalize_http_url)
        .collect::<BTreeSet<_>>();
    let feed_metadata = FeedMetadata {
        title: feed
            .title
            .as_ref()
            .and_then(|title| clean(Some(title.content.clone())))
            .or_else(|| target.display_name.clone()),
        author: feed
            .authors
            .first()
            .and_then(|person| clean(Some(person.name.clone()))),
        description: feed
            .description
            .as_ref()
            .and_then(|value| clean(Some(value.content.clone()))),
    };
    // Only podcast episode identity needs a whole-feed duplicate-page scan.
    let repeated_entry_urls = if target.scraper_type == "podcast_rss" {
        repeated_entry_urls(&feed.entries)
    } else {
        BTreeSet::new()
    };
    let podcast_metadata = if target.scraper_type == "podcast_rss" {
        podcast_entry_metadata(bytes)
    } else {
        Vec::new()
    };
    let mut entries = Vec::new();
    let mut seen = BTreeSet::new();
    let empty_podcast_metadata = PodcastEntryMetadata::default();
    for (entry_index, entry) in feed.entries.iter().enumerate() {
        let podcast = podcast_metadata
            .get(entry_index)
            .unwrap_or(&empty_podcast_metadata);
        match normalize_feed_entry(
            target,
            entry,
            &feed_metadata,
            &repeated_entry_urls,
            podcast,
            &feed_urls,
        ) {
            Ok(Some(item)) if !skip.contains(&item.url) && seen.insert(item.url.clone()) => {
                entries.push(Ok(Box::new(item)));
                if seen.len() >= target.limit.clamp(1, 100) {
                    break;
                }
            }
            Ok(_) => {}
            Err(error) => entries.push(Err(error)),
        }
    }
    Ok(FeedHead { entries })
}

fn normalize_feed_entry(
    target: &FeedScrapeTarget,
    entry: &feed_rs::model::Entry,
    feed: &FeedMetadata,
    repeated_entry_urls: &BTreeSet<String>,
    podcast: &PodcastEntryMetadata,
    feed_urls: &BTreeSet<String>,
) -> Result<Option<ScrapedContentItem>, String> {
    let title = entry
        .title
        .as_ref()
        .and_then(|value| clean(Some(value.content.clone())));
    if should_skip_entry(target, title.as_deref()) {
        return Ok(None);
    }
    let audio_url = entry_audio_url(entry);
    if target.scraper_type == "podcast_rss" && audio_url.is_none() {
        return Err(format!(
            "{}: podcast entry has no usable audio enclosure",
            entry.id
        ));
    }
    // A resolved empty/fragment-only link must not ingest the feed document itself.
    let Some(url) = feed_entry_url(
        target,
        entry,
        audio_url.as_deref(),
        repeated_entry_urls,
        feed_urls,
    )
    .and_then(|value| normalize_http_url(&value))
    .filter(|url| !feed_urls.contains(url)) else {
        return Err(format!("{}: feed entry has no usable URL", entry.id));
    };
    if url.chars().count() > 2048 {
        return Err("feed_entry_url_too_long".to_owned());
    }
    let title = title.map(|value| value.chars().take(500).collect());
    let published_at = entry.published.or(entry.updated);
    let author = entry_author(entry, feed);
    let body = entry
        .content
        .as_ref()
        .and_then(|content| clean_body(content.body.clone()))
        .or_else(|| {
            entry
                .summary
                .as_ref()
                .and_then(|summary| clean_body(Some(summary.content.clone())))
        });
    let platform = feed_platform(target);
    let content_type = target.content_type();
    let source = target
        .display_name
        .clone()
        .or_else(|| feed.title.clone())
        .or_else(|| domain_of(&target.feed_url))
        .map(|value| value.chars().take(100).collect::<String>());
    let feed_name = if target.scraper_type == "podcast_rss" {
        source.clone()
    } else {
        feed.title.clone()
    };
    let tags = entry
        .categories
        .iter()
        .map(|category| category.term.clone())
        .collect::<Vec<_>>();
    let word_count = body
        .as_deref()
        .map_or(0, |value| value.split_whitespace().count());
    let metadata = json!({
        "platform": platform,
        "source": source,
        "source_domain": domain_of(&url),
        "feed_url": target.feed_url,
        "feed_config_id": target.config_id,
        "feed_name": feed_name,
        "feed_title": feed.title,
        "feed_description": feed.description,
        "author": author,
        "publication_date": published_at.map(|value| value.to_rfc3339()),
        "rss_content": body.clone(),
        "description": body,
        "word_count": word_count,
        "tags": tags,
        "audio_url": audio_url,
        "entry_id": entry.id,
        "episode_number": podcast.episode_number,
        "duration": podcast.duration_seconds,
        "duration_seconds": podcast.duration_seconds,
    });
    Ok(Some(ScrapedContentItem {
        url: url.clone(),
        source_url: url,
        title,
        content_type: content_type.to_owned(),
        user_id: target.user_id,
        source,
        platform: platform.to_owned(),
        metadata,
        published_at,
        config_id: target.config_id,
    }))
}

fn feed_entry_url(
    target: &FeedScrapeTarget,
    entry: &feed_rs::model::Entry,
    audio_url: Option<&str>,
    repeated_entry_urls: &BTreeSet<String>,
    feed_urls: &BTreeSet<String>,
) -> Option<String> {
    if target.scraper_type != "podcast_rss" {
        return entry_html_url(entry);
    }
    entry_html_url(entry)
        .filter(|value| {
            is_specific_entry_url(value)
                && normalize_http_url(value).is_some_and(|url| {
                    !feed_urls.contains(&url) && !repeated_entry_urls.contains(&url)
                })
        })
        .or_else(|| {
            is_specific_entry_url(&entry.id)
                .then(|| entry.id.clone())
                .filter(|value| {
                    normalize_http_url(value).is_some_and(|url| !feed_urls.contains(&url))
                })
        })
        .or_else(|| audio_url.map(str::to_owned))
}

fn repeated_entry_urls(entries: &[feed_rs::model::Entry]) -> BTreeSet<String> {
    let mut counts = BTreeMap::<String, usize>::new();
    for url in entries
        .iter()
        .filter_map(entry_html_url)
        .filter_map(|value| normalize_http_url(&value))
    {
        *counts.entry(url).or_default() += 1;
    }
    counts
        .into_iter()
        .filter_map(|(url, count)| (count > 1).then_some(url))
        .collect()
}

fn feed_platform(target: &FeedScrapeTarget) -> &'static str {
    match target.scraper_type.as_str() {
        "podcast_rss" => "podcast",
        "substack" => "substack",
        _ => "atom",
    }
}

fn is_specific_entry_url(value: &str) -> bool {
    let Ok(url) = Url::parse(value.trim()) else {
        return false;
    };
    matches!(url.scheme(), "http" | "https")
        && url.host().is_some()
        && (!matches!(url.path(), "" | "/") || url.query().is_some() || url.fragment().is_some())
}

fn is_substack_audio_title(title: &str) -> bool {
    title
        .split(|character: char| !character.is_alphanumeric())
        .any(|word| matches!(word.to_ascii_lowercase().as_str(), "podcast" | "transcript"))
}

fn should_skip_entry(target: &FeedScrapeTarget, title: Option<&str>) -> bool {
    target.scraper_type == "substack" && title.is_some_and(is_substack_audio_title)
}

fn clean_body(value: Option<String>) -> Option<String> {
    value
        .map(|value| value.trim().to_owned())
        .filter(|value| !value.is_empty())
}

fn entry_author(entry: &feed_rs::model::Entry, feed: &FeedMetadata) -> Option<String> {
    entry
        .authors
        .first()
        .and_then(|person| clean(Some(person.name.clone())))
        .or_else(|| {
            entry
                .media
                .iter()
                .flat_map(|media| media.credits.iter())
                .find_map(|credit| clean(Some(credit.entity.clone())))
        })
        .or_else(|| feed.author.clone())
}
