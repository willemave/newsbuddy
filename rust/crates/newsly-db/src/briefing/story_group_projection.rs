//! Projects L1 + L2 News cluster metadata for Stage 1 story-group segments.

use std::collections::{BTreeSet, HashMap, HashSet};

use chrono::{DateTime, NaiveDateTime, Utc};
use serde_json::Value;
use sqlx::{FromRow, PgPool};

use super::{
    BriefingRepositoryError, BriefingSegmentProjection, BriefingSourceProjection,
    BriefingStoryGroupProjection, NewsBriefingSourceProjection, parse_source_ids,
};
use crate::news_publisher::{canonical_article_url_key, normalized_publisher_key};
use crate::news_visibility::{SUBSCRIBED_AGGREGATORS_CTE, visible_news_predicate};

#[derive(Debug, FromRow)]
struct ClusterMemberRow {
    id: i64,
    representative_news_item_id: i64,
    platform: Option<String>,
    source_label: Option<String>,
    article_domain: Option<String>,
    raw_metadata: Value,
    article_url: Option<String>,
    canonical_story_url: Option<String>,
    canonical_item_url: Option<String>,
    published_at: Option<NaiveDateTime>,
    processed_at: Option<NaiveDateTime>,
    ingested_at: NaiveDateTime,
}

#[derive(Debug, Clone)]
struct CandidateArticle {
    source_key: String,
    id: i64,
    publisher_key: String,
    url_key: Option<String>,
    timestamp: DateTime<Utc>,
}

/// Populates `story_group` on each `story_group` segment and returns any additional L1 member
/// `source_keys` that need full `BriefingSourceProjection` and read-state loading.
pub(super) async fn attach_story_group_metadata(
    pool: &PgPool,
    user_id: i64,
    segments: &mut [BriefingSegmentProjection],
    loaded_sources: &HashMap<String, BriefingSourceProjection>,
) -> Result<Vec<String>, BriefingRepositoryError> {
    let rep_keys: Vec<String> = segments
        .iter()
        .filter(|segment| segment.kind == "story_group")
        .flat_map(|segment| segment.source_keys.iter().cloned())
        .collect();
    if rep_keys.is_empty() {
        return Ok(Vec::new());
    }
    let (_, rep_ids) = parse_source_ids(&rep_keys);
    let members = if rep_ids.is_empty() {
        Vec::new()
    } else {
        sqlx::query_as::<_, ClusterMemberRow>(sqlx::AssertSqlSafe(format!(
            r#"
            {SUBSCRIBED_AGGREGATORS_CTE}
            SELECT news.id::bigint AS id,
                   news.representative_news_item_id::bigint AS representative_news_item_id,
                   news.platform, news.source_label, news.article_domain,
                   news.raw_metadata::jsonb AS raw_metadata,
                   news.article_url, news.canonical_story_url, news.canonical_item_url,
                   news.published_at, news.processed_at, news.ingested_at
            FROM news_items AS news
            WHERE news.representative_news_item_id = ANY($2::bigint[])
              AND news.status = 'ready'
              AND {visibility}
            ORDER BY COALESCE(news.published_at, news.processed_at, news.ingested_at) DESC, news.id DESC
            "#,
            visibility = visible_news_predicate("news")
        )))
        .bind(user_id)
        .bind(&rep_ids)
        .fetch_all(pool)
        .await?
    };

    let mut members_by_rep: HashMap<i64, Vec<CandidateArticle>> = HashMap::new();
    for row in members {
        let timestamp = row
            .published_at
            .or(row.processed_at)
            .unwrap_or(row.ingested_at)
            .and_utc();
        let publisher_key = normalized_publisher_key(
            &row.raw_metadata,
            row.article_domain.as_deref(),
            row.source_label.as_deref(),
            row.platform.as_deref(),
            row.article_url.as_deref(),
            row.canonical_story_url.as_deref(),
        );
        let url_key = canonical_article_url_key(
            row.article_url.as_deref(),
            row.canonical_story_url.as_deref(),
            row.canonical_item_url.as_deref(),
        );
        members_by_rep
            .entry(row.representative_news_item_id)
            .or_default()
            .push(CandidateArticle {
                source_key: format!("news:{}", row.id),
                id: row.id,
                publisher_key,
                url_key,
                timestamp,
            });
    }

    let mut extra_source_keys = Vec::new();
    let mut seen_extra = HashSet::new();

    for segment in segments.iter_mut().filter(|s| s.kind == "story_group") {
        let Some(lead_key) = segment.source_keys.first().cloned() else {
            continue;
        };
        let mut all_articles = Vec::new();
        let mut seen_article_keys = HashSet::new();
        for key in &segment.source_keys {
            if let Some(BriefingSourceProjection::News(news)) = loaded_sources.get(key) {
                if seen_article_keys.insert(key.clone()) {
                    all_articles.push(candidate_from_projection(key, news));
                }
                if let Some(l1_members) = members_by_rep.get(&news.id) {
                    for member in l1_members {
                        if seen_article_keys.insert(member.source_key.clone()) {
                            all_articles.push(member.clone());
                        }
                    }
                }
            }
        }
        let publishers: BTreeSet<&str> = all_articles
            .iter()
            .map(|article| article.publisher_key.as_str())
            .collect();
        let source_count = publishers.len().max(1);
        let newest_published_at = all_articles
            .iter()
            .map(|article| article.timestamp)
            .max()
            .unwrap_or(segment.created_at);

        let lead = all_articles
            .iter()
            .find(|article| article.source_key == lead_key);
        let lead_publisher = lead.map(|article| article.publisher_key.as_str());
        let lead_url = lead.and_then(|article| article.url_key.as_deref());

        let mut candidates: Vec<&CandidateArticle> = all_articles
            .iter()
            .filter(|article| article.source_key != lead_key)
            .collect();
        candidates.sort_by(|left, right| {
            right
                .timestamp
                .cmp(&left.timestamp)
                .then(right.id.cmp(&left.id))
        });

        let mut related_source_keys = Vec::new();
        let mut used_publishers: HashSet<&str> = lead_publisher.into_iter().collect();
        let mut used_urls: HashSet<&str> = lead_url.into_iter().collect();

        // Pass 1: up to 2 newest distinct-URL articles from publishers distinct from the lead
        // and from each other.
        for candidate in &candidates {
            if related_source_keys.len() >= 2 {
                break;
            }
            if let Some(url) = candidate.url_key.as_deref()
                && used_urls.contains(url)
            {
                continue;
            }
            if used_publishers.contains(candidate.publisher_key.as_str()) {
                continue;
            }
            used_publishers.insert(candidate.publisher_key.as_str());
            if let Some(url) = candidate.url_key.as_deref() {
                used_urls.insert(url);
            }
            related_source_keys.push(candidate.source_key.clone());
        }

        // Pass 2: if a multi-article group shares one publisher across distinct URLs, still
        // fill up to 2 distinct-URL related lines rather than hiding the merge.
        if related_source_keys.len() < 2 {
            for candidate in &candidates {
                if related_source_keys.len() >= 2 {
                    break;
                }
                if related_source_keys.contains(&candidate.source_key) {
                    continue;
                }
                if let Some(url) = candidate.url_key.as_deref()
                    && used_urls.contains(url)
                {
                    continue;
                }
                if let Some(url) = candidate.url_key.as_deref() {
                    used_urls.insert(url);
                }
                related_source_keys.push(candidate.source_key.clone());
            }
        }

        for key in &related_source_keys {
            if !loaded_sources.contains_key(key) && seen_extra.insert(key.clone()) {
                extra_source_keys.push(key.clone());
            }
        }

        segment.story_group = Some(BriefingStoryGroupProjection {
            lead_source_key: lead_key,
            related_source_keys,
            source_count,
            newest_published_at,
        });
    }

    Ok(extra_source_keys)
}

fn candidate_from_projection(
    source_key: &str,
    news: &NewsBriefingSourceProjection,
) -> CandidateArticle {
    let timestamp = news
        .published_at
        .or(news.processed_at)
        .unwrap_or(news.ingested_at);
    let publisher_key = normalized_publisher_key(
        &news.raw_metadata,
        news.article_domain.as_deref(),
        news.source_label.as_deref(),
        news.platform.as_deref(),
        news.article_url.as_deref(),
        news.canonical_story_url.as_deref(),
    );
    let url_key = canonical_article_url_key(
        news.article_url.as_deref(),
        news.canonical_story_url.as_deref(),
        news.canonical_item_url.as_deref(),
    );
    CandidateArticle {
        source_key: source_key.to_owned(),
        id: news.id,
        publisher_key,
        url_key,
        timestamp,
    }
}
