//! Per-host cached site favicons for Briefing News rows.

use std::collections::{HashMap, HashSet};

use chrono::{DateTime, Duration, Utc};
use serde_json::Value;
use sqlx::{FromRow, PgPool, Postgres, Transaction};

use crate::news_publisher::{resolve_favicon_host, resolve_news_publisher};

/// Ready favicons stay fresh for 30 days before the scheduler may refresh them.
pub const READY_FAVICON_TTL_DAYS: i64 = 30;
/// Failed resolutions back off for 24 hours before another automatic attempt.
pub const FAILED_FAVICON_RETRY_HOURS: i64 = 24;
/// Backfill window over recent ready news items.
const BACKFILL_LOOKBACK_DAYS: i64 = 14;

#[derive(Debug, Clone, PartialEq, Eq, FromRow)]
pub struct SiteFaviconRecord {
    pub host: String,
    pub status: String,
    pub source: Option<String>,
    pub asset_path: Option<String>,
    pub content_hash: Option<String>,
    pub has_dark_glyph: bool,
    pub source_width: Option<i32>,
    pub source_height: Option<i32>,
    pub attempt_count: i32,
    pub last_error: Option<String>,
    pub fetched_at: Option<DateTime<Utc>>,
    pub retry_after: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, PartialEq, Eq, FromRow)]
pub struct ReadySiteFavicon {
    pub host: String,
    pub asset_path: String,
    pub content_hash: String,
    pub has_dark_glyph: bool,
}

impl ReadySiteFavicon {
    #[must_use]
    pub fn public_url(&self) -> String {
        format!("/static/images/{}", self.asset_path)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReadySiteFaviconUpsert {
    pub host: String,
    pub source: String,
    pub asset_path: String,
    pub content_hash: String,
    pub has_dark_glyph: bool,
    pub source_width: Option<i32>,
    pub source_height: Option<i32>,
    pub fetched_at: DateTime<Utc>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BackfillFaviconCandidate {
    pub host: String,
    pub publisher_name: Option<String>,
}

#[derive(Debug, FromRow)]
struct RecentNewsHostRow {
    article_domain: Option<String>,
    article_url: Option<String>,
    canonical_story_url: Option<String>,
    source_label: Option<String>,
    raw_metadata: Value,
}

/// Batch-loads all `ready` favicons for the given normalized hosts.
pub async fn load_ready_favicons_by_hosts(
    pool: &PgPool,
    hosts: &[String],
) -> Result<HashMap<String, ReadySiteFavicon>, sqlx::Error> {
    if hosts.is_empty() {
        return Ok(HashMap::new());
    }
    let rows = sqlx::query_as::<_, ReadySiteFavicon>(
        r#"
        SELECT host, asset_path, content_hash, has_dark_glyph
        FROM site_favicons
        WHERE host = ANY($1::text[])
          AND status = 'ready'
          AND asset_path IS NOT NULL
          AND content_hash IS NOT NULL
        "#,
    )
    .bind(hosts)
    .fetch_all(pool)
    .await?;
    Ok(rows
        .into_iter()
        .map(|row| (row.host.clone(), row))
        .collect())
}

/// Loads one host's current `site_favicons` row, if present.
pub async fn load_site_favicon(
    pool: &PgPool,
    host: &str,
) -> Result<Option<SiteFaviconRecord>, sqlx::Error> {
    sqlx::query_as::<_, SiteFaviconRecord>(
        r#"
        SELECT
            host,
            status,
            source,
            asset_path,
            content_hash,
            has_dark_glyph,
            source_width,
            source_height,
            attempt_count,
            last_error,
            fetched_at,
            retry_after
        FROM site_favicons
        WHERE host = $1
        "#,
    )
    .bind(host)
    .fetch_optional(pool)
    .await
}

/// Returns whether a host has no fresh `ready` favicon and is not inside a failure backoff window.
pub async fn host_needs_resolution(
    transaction: &mut Transaction<'_, Postgres>,
    host: &str,
    now: DateTime<Utc>,
) -> Result<bool, sqlx::Error> {
    let stale_before = now - Duration::days(READY_FAVICON_TTL_DAYS);
    let fresh_or_backing_off: bool = sqlx::query_scalar(
        r#"
        SELECT EXISTS (
            SELECT 1
            FROM site_favicons
            WHERE host = $1
              AND (
                  (status = 'ready' AND fetched_at > $2)
                  OR (status = 'failed' AND retry_after > $3)
              )
        )
        "#,
    )
    .bind(host)
    .bind(stale_before)
    .bind(now)
    .fetch_one(&mut **transaction)
    .await?;
    Ok(!fresh_or_backing_off)
}

/// Persists a resolved `ready` favicon inside the worker's exact-lease transaction and returns
/// the superseded `asset_path` (if any and different) so the caller can remove the old file.
pub async fn upsert_ready_favicon(
    transaction: &mut Transaction<'_, Postgres>,
    input: &ReadySiteFaviconUpsert,
) -> Result<Option<String>, sqlx::Error> {
    let previous_path: Option<String> = sqlx::query_scalar(
        r#"
        SELECT asset_path
        FROM site_favicons
        WHERE host = $1
        FOR UPDATE
        "#,
    )
    .bind(&input.host)
    .fetch_optional(&mut **transaction)
    .await?
    .flatten();

    sqlx::query(
        r#"
        INSERT INTO site_favicons (
            host,
            status,
            source,
            asset_path,
            content_hash,
            has_dark_glyph,
            source_width,
            source_height,
            attempt_count,
            last_error,
            fetched_at,
            retry_after,
            created_at,
            updated_at
        )
        VALUES (
            $1, 'ready', $2, $3, $4, $5, $6, $7, 1, NULL, $8, NULL,
            timezone('UTC', clock_timestamp()),
            timezone('UTC', clock_timestamp())
        )
        ON CONFLICT (host) DO UPDATE
        SET
            status = 'ready',
            source = EXCLUDED.source,
            asset_path = EXCLUDED.asset_path,
            content_hash = EXCLUDED.content_hash,
            has_dark_glyph = EXCLUDED.has_dark_glyph,
            source_width = EXCLUDED.source_width,
            source_height = EXCLUDED.source_height,
            attempt_count = site_favicons.attempt_count + 1,
            last_error = NULL,
            fetched_at = EXCLUDED.fetched_at,
            retry_after = NULL,
            updated_at = timezone('UTC', clock_timestamp())
        "#,
    )
    .bind(&input.host)
    .bind(&input.source)
    .bind(&input.asset_path)
    .bind(&input.content_hash)
    .bind(input.has_dark_glyph)
    .bind(input.source_width)
    .bind(input.source_height)
    .bind(input.fetched_at)
    .execute(&mut **transaction)
    .await?;

    Ok(previous_path.filter(|path| path != &input.asset_path))
}

/// Extends `fetched_at` on an existing `ready` favicon after a 30-day refresh finds no newer
/// crisp real icon, preserving the current asset and avoiding repeat paid fallback calls.
pub async fn touch_ready_favicon(
    transaction: &mut Transaction<'_, Postgres>,
    host: &str,
    now: DateTime<Utc>,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        r#"
        UPDATE site_favicons
        SET
            fetched_at = $2,
            attempt_count = attempt_count + 1,
            last_error = NULL,
            updated_at = timezone('UTC', clock_timestamp())
        WHERE host = $1
          AND status = 'ready'
        "#,
    )
    .bind(host)
    .bind(now)
    .execute(&mut **transaction)
    .await?;
    Ok(())
}

/// Persists a failed favicon resolution with backoff. If a `ready` favicon already exists (for
/// example during a 30-day refresh attempt), the ready row is preserved and its `fetched_at` is
/// pushed forward by 24 hours instead of regressing to `failed`.
pub async fn upsert_failed_favicon(
    transaction: &mut Transaction<'_, Postgres>,
    host: &str,
    error_message: &str,
    now: DateTime<Utc>,
    retry_after: DateTime<Utc>,
) -> Result<(), sqlx::Error> {
    let bounded_error: String = error_message.chars().take(500).collect();
    let refresh_backoff_fetched_at =
        now - Duration::days(READY_FAVICON_TTL_DAYS) + Duration::hours(FAILED_FAVICON_RETRY_HOURS);
    sqlx::query(
        r#"
        INSERT INTO site_favicons (
            host,
            status,
            source,
            asset_path,
            content_hash,
            has_dark_glyph,
            attempt_count,
            last_error,
            fetched_at,
            retry_after,
            created_at,
            updated_at
        )
        VALUES (
            $1, 'failed', NULL, NULL, NULL, false, 1, $2, NULL, $3,
            timezone('UTC', clock_timestamp()),
            timezone('UTC', clock_timestamp())
        )
        ON CONFLICT (host) DO UPDATE
        SET
            status = CASE
                WHEN site_favicons.status = 'ready' THEN 'ready'
                ELSE 'failed'
            END,
            attempt_count = site_favicons.attempt_count + 1,
            last_error = EXCLUDED.last_error,
            fetched_at = CASE
                WHEN site_favicons.status = 'ready' THEN $4
                ELSE site_favicons.fetched_at
            END,
            retry_after = CASE
                WHEN site_favicons.status = 'ready' THEN NULL
                ELSE EXCLUDED.retry_after
            END,
            updated_at = timezone('UTC', clock_timestamp())
        "#,
    )
    .bind(host)
    .bind(&bounded_error)
    .bind(retry_after)
    .bind(refresh_backoff_fetched_at)
    .execute(&mut **transaction)
    .await?;
    Ok(())
}

/// Returns up to `limit` distinct normalized hosts from recent ready `news_items` that need
/// favicon resolution (missing, stale `ready`, or expired `failed` backoff) and do not currently
/// have an active `resolve_site_favicon` task queued.
pub async fn scheduled_backfill_hosts(
    transaction: &mut Transaction<'_, Postgres>,
    now: DateTime<Utc>,
    limit: usize,
) -> Result<Vec<BackfillFaviconCandidate>, sqlx::Error> {
    if limit == 0 {
        return Ok(Vec::new());
    }
    let lookback = (now - Duration::days(BACKFILL_LOOKBACK_DAYS)).naive_utc();
    let rows = sqlx::query_as::<_, RecentNewsHostRow>(
        r#"
        SELECT
            article_domain,
            article_url,
            canonical_story_url,
            source_label,
            COALESCE(raw_metadata, '{}'::json) AS raw_metadata
        FROM news_items
        WHERE status = 'ready'
          AND ingested_at >= $1
        ORDER BY ingested_at DESC, id DESC
        LIMIT 1500
        "#,
    )
    .bind(lookback)
    .fetch_all(&mut **transaction)
    .await?;

    let mut ordered_candidates = Vec::new();
    let mut seen_hosts = HashSet::new();
    for row in rows {
        let Some(host) = resolve_favicon_host(
            row.article_domain.as_deref(),
            row.article_url.as_deref(),
            row.canonical_story_url.as_deref(),
        ) else {
            continue;
        };
        if seen_hosts.insert(host.clone()) {
            let publisher_name = resolve_news_publisher(
                &row.raw_metadata,
                row.article_domain.as_deref(),
                row.source_label.as_deref(),
                row.article_url.as_deref(),
                row.canonical_story_url.as_deref(),
            );
            ordered_candidates.push(BackfillFaviconCandidate {
                host,
                publisher_name,
            });
        }
    }
    if ordered_candidates.is_empty() {
        return Ok(Vec::new());
    }

    let all_hosts: Vec<String> = ordered_candidates
        .iter()
        .map(|candidate| candidate.host.clone())
        .collect();
    let stale_before = now - Duration::days(READY_FAVICON_TTL_DAYS);
    let skipped_hosts: Vec<String> = sqlx::query_scalar(
        r#"
        SELECT host
        FROM site_favicons
        WHERE host = ANY($1::text[])
          AND (
              (status = 'ready' AND fetched_at > $2)
              OR (status = 'failed' AND retry_after > $3)
          )
        UNION
        SELECT substring(dedupe_key FROM 14)
        FROM processing_tasks
        WHERE task_type = 'resolve_site_favicon'
          AND status IN ('pending', 'processing')
          AND dedupe_key IS NOT NULL
          AND dedupe_key LIKE 'site-favicon:%'
        "#,
    )
    .bind(&all_hosts)
    .bind(stale_before)
    .bind(now)
    .fetch_all(&mut **transaction)
    .await?;
    let skipped_set: HashSet<String> = skipped_hosts.into_iter().collect();

    Ok(ordered_candidates
        .into_iter()
        .filter(|candidate| !skipped_set.contains(&candidate.host))
        .take(limit)
        .collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[sqlx::test(migrations = false)]
    async fn ready_and_failed_favicon_transitions_preserve_working_icons(pool: PgPool) {
        crate::run_migrations(&pool).await.unwrap();
        let now = Utc::now();

        let mut tx = pool.begin().await.unwrap();
        assert!(
            host_needs_resolution(&mut tx, "nytimes.com", now)
                .await
                .unwrap()
        );
        let old = upsert_ready_favicon(
            &mut tx,
            &ReadySiteFaviconUpsert {
                host: "nytimes.com".to_owned(),
                source: "direct".to_owned(),
                asset_path: "favicons/abc-111.png".to_owned(),
                content_hash: "111".to_owned(),
                has_dark_glyph: true,
                source_width: Some(48),
                source_height: Some(48),
                fetched_at: now,
            },
        )
        .await
        .unwrap();
        assert_eq!(old, None);
        assert!(
            !host_needs_resolution(&mut tx, "nytimes.com", now)
                .await
                .unwrap()
        );

        // Refresh failure must never regress an existing ready favicon to failed.
        upsert_failed_favicon(
            &mut tx,
            "nytimes.com",
            "timeout",
            now,
            now + Duration::hours(24),
        )
        .await
        .unwrap();
        tx.commit().await.unwrap();

        let ready = load_ready_favicons_by_hosts(&pool, &["nytimes.com".to_owned()])
            .await
            .unwrap();
        let item = ready.get("nytimes.com").expect("ready favicon preserved");
        assert_eq!(item.public_url(), "/static/images/favicons/abc-111.png");
        assert!(item.has_dark_glyph);

        // Replacing ready asset returns previous asset path for cleanup.
        let mut tx = pool.begin().await.unwrap();
        let superseded = upsert_ready_favicon(
            &mut tx,
            &ReadySiteFaviconUpsert {
                host: "nytimes.com".to_owned(),
                source: "direct".to_owned(),
                asset_path: "favicons/abc-222.png".to_owned(),
                content_hash: "222".to_owned(),
                has_dark_glyph: true,
                source_width: Some(64),
                source_height: Some(64),
                fetched_at: now,
            },
        )
        .await
        .unwrap();
        assert_eq!(superseded.as_deref(), Some("favicons/abc-111.png"));
        tx.commit().await.unwrap();
    }

    #[sqlx::test(migrations = false)]
    async fn scheduled_backfill_skips_fresh_ready_active_tasks_and_unexpired_backoffs(
        pool: PgPool,
    ) {
        crate::run_migrations(&pool).await.unwrap();
        let now = Utc::now();
        let ingested = now.naive_utc();

        for (idx, domain) in [
            "fresh.example.com",
            "queued.example.com",
            "backoff.example.com",
            "expired-fail.example.com",
            "missing.example.com",
            "news.ycombinator.com",
        ]
        .iter()
        .enumerate()
        {
            sqlx::query(
                r#"
                INSERT INTO news_items (
                    ingest_key, visibility_scope, platform, source_type,
                    article_domain, article_url, status, summary_text,
                    raw_metadata, ingested_at, created_at, updated_at
                )
                VALUES (
                    $1, 'global', 'hackernews', 'aggregator',
                    $2, $3, 'ready', 'Summary',
                    '{}'::json, $4, $4, $4
                )
                "#,
            )
            .bind(format!("favicon-backfill-{idx}"))
            .bind(domain)
            .bind(format!("https://{domain}/story-{idx}"))
            .bind(ingested)
            .execute(&pool)
            .await
            .unwrap();
        }

        let mut tx = pool.begin().await.unwrap();
        upsert_ready_favicon(
            &mut tx,
            &ReadySiteFaviconUpsert {
                host: "fresh.example.com".to_owned(),
                source: "direct".to_owned(),
                asset_path: "favicons/fresh.png".to_owned(),
                content_hash: "111".to_owned(),
                has_dark_glyph: false,
                source_width: Some(64),
                source_height: Some(64),
                fetched_at: now,
            },
        )
        .await
        .unwrap();
        upsert_failed_favicon(
            &mut tx,
            "backoff.example.com",
            "err",
            now,
            now + Duration::hours(12),
        )
        .await
        .unwrap();
        upsert_failed_favicon(
            &mut tx,
            "expired-fail.example.com",
            "err",
            now - Duration::hours(30),
            now - Duration::hours(1),
        )
        .await
        .unwrap();
        sqlx::query(
            r#"
            INSERT INTO processing_tasks (
                task_type, queue_name, status, dedupe_key, payload, priority,
                executor_runtime, executor_version, executor_namespace, created_at, available_at
            )
            VALUES (
                'resolve_site_favicon', 'image', 'pending', 'site-favicon:queued.example.com',
                '{"host":"queued.example.com"}'::json, -10,
                'rust', 1, 'resolve_site_favicon', $1, $1
            )
            "#,
        )
        .bind(ingested)
        .execute(&mut *tx)
        .await
        .unwrap();

        let candidates = scheduled_backfill_hosts(&mut tx, now, 25).await.unwrap();
        tx.commit().await.unwrap();

        let hosts: Vec<&str> = candidates.iter().map(|c| c.host.as_str()).collect();
        assert!(hosts.contains(&"missing.example.com"));
        assert!(hosts.contains(&"expired-fail.example.com"));
        assert!(!hosts.contains(&"fresh.example.com"));
        assert!(!hosts.contains(&"queued.example.com"));
        assert!(!hosts.contains(&"backoff.example.com"));
        assert!(!hosts.contains(&"news.ycombinator.com"));
    }
}
