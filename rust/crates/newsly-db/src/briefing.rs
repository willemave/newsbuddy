use std::collections::{BTreeSet, HashMap, HashSet};

use chrono::{DateTime, NaiveDateTime, Utc};
use serde_json::Value;
use sqlx::{FromRow, PgPool, Postgres, Transaction};
use thiserror::Error;

mod narration;
mod read_state;
mod source_loading;
mod story_group_projection;
use read_state::read_source_keys_pool;
use source_loading::load_sources;
use story_group_projection::attach_story_group_metadata;
#[cfg(test)]
mod tests;

pub use narration::{prepare_briefing_narration, retry_briefing_narration};
pub(crate) use read_state::read_source_keys;
pub use read_state::{
    ensure_briefing_state_version, mark_briefing_lens_read, mark_briefing_sources_read,
};

const DEFAULT_MASTHEAD_TITLE: &str = "The Unread Times";
const DEFAULT_MASTHEAD_DECK: &str = "A fresh edition will appear as unread sources arrive.";
const BRIEFING_NARRATION_KIND: &str = "briefing_narration";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BriefingStateProjection {
    pub version: i32,
    pub masthead_title: String,
    pub masthead_deck: String,
}

#[derive(Debug, Clone, PartialEq, Eq, FromRow)]
pub struct BriefingLensProjection {
    pub id: i64,
    pub key: String,
    pub tier: String,
    pub title: String,
    pub deck: String,
    pub position: i32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BriefingStoryGroupProjection {
    pub lead_source_key: String,
    pub related_source_keys: Vec<String>,
    pub source_count: usize,
    pub newest_published_at: DateTime<Utc>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct BriefingSegmentProjection {
    pub id: i64,
    pub created_at: DateTime<Utc>,
    pub status: String,
    pub kind: String,
    pub story_group: Option<BriefingStoryGroupProjection>,
    pub interest_score: Option<i32>,
    pub narration_text: String,
    pub blocks: Value,
    pub source_keys: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BriefingSegmentMetadataProjection {
    pub id: i64,
    pub lens_id: i64,
    pub created_at: DateTime<Utc>,
    pub source_keys: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FirstRunSourceProjection {
    pub display_name: String,
    pub position: i32,
    pub status: String,
    pub processed_item_count: i32,
    pub completed_at: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BriefingFirstRunProjection {
    pub pending_news: bool,
    pub run_id: i64,
    pub revision: i32,
    pub sources: Vec<FirstRunSourceProjection>,
    pub tiers: Vec<crate::first_edition_progress::FirstRunTierProjection>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct BriefingIndexProjection {
    pub state: BriefingStateProjection,
    pub reading_experience: String,
    pub lenses: Vec<BriefingLensProjection>,
    pub segments: Vec<BriefingSegmentMetadataProjection>,
    pub read_source_keys: HashSet<String>,
    pub pending_lens_keys: HashSet<String>,
    pub first_run: Option<BriefingFirstRunProjection>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BriefingIndexValidatorProjection {
    pub version: i32,
    pub first_run_id: i64,
    pub first_run_revision: i32,
    pub reading_experience: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BriefingRefreshTaskProjection {
    pub status: String,
    pub version: i32,
}

#[derive(Debug, Clone, PartialEq)]
pub struct ContentBriefingSourceProjection {
    pub id: i64,
    pub content_type: String,
    pub url: String,
    pub source_url: Option<String>,
    pub title: Option<String>,
    pub source: Option<String>,
    pub metadata: Value,
    pub source_char_count: Option<i32>,
    pub created_at: DateTime<Utc>,
    pub publication_date: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct NewsBriefingSourceProjection {
    pub id: i64,
    pub platform: Option<String>,
    pub source_label: Option<String>,
    pub article_domain: Option<String>,
    pub summary_text: Option<String>,
    pub summary_key_points: Value,
    pub raw_metadata: Value,
    pub article_url: Option<String>,
    pub canonical_story_url: Option<String>,
    pub canonical_item_url: Option<String>,
    pub published_at: Option<DateTime<Utc>>,
    pub processed_at: Option<DateTime<Utc>>,
    pub ingested_at: DateTime<Utc>,
    pub created_at: DateTime<Utc>,
    pub favicon_url: Option<String>,
    pub favicon_has_dark_glyph: bool,
    pub discussion: Option<BriefingDiscussionProjection>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct BriefingDiscussionProjection {
    pub platform: String,
    pub comment_count: Option<i32>,
    pub discussion_url: Option<String>,
    pub summary: Option<Value>,
    pub summary_status: String,
    pub last_refresh_status: String,
    pub summary_generated_at: Option<DateTime<Utc>>,
    pub last_comments_fetched_at: Option<DateTime<Utc>>,
    pub last_count_checked_at: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum BriefingSourceProjection {
    Content(ContentBriefingSourceProjection),
    News(NewsBriefingSourceProjection),
}

#[derive(Debug, Clone, PartialEq)]
pub struct BriefingLensPageProjection {
    pub state: BriefingStateProjection,
    pub reading_experience: String,
    pub lens: BriefingLensProjection,
    pub segment_count: usize,
    pub all_source_keys: Vec<String>,
    pub read_source_keys: HashSet<String>,
    pub segments: Vec<BriefingSegmentProjection>,
    pub sources: HashMap<String, BriefingSourceProjection>,
    pub has_more: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BriefingLensCursorProjection {
    pub lens_id: i64,
    pub segment_id: i64,
    pub created_at: NaiveDateTime,
    pub presentation: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BriefingReadMarkProjection {
    pub marked: usize,
    pub retired: usize,
    pub version: i32,
}

#[derive(Debug, Clone, PartialEq)]
pub struct AudioEpisodeProjection {
    pub id: i64,
    pub kind: String,
    pub status: String,
    pub title: String,
    pub source_content_id: Option<i64>,
    pub source_item_ids: Value,
    pub source_snapshot: Value,
    pub script_text: Option<String>,
    pub audio_storage_path: Option<String>,
    pub duration_seconds: Option<i32>,
    pub error_message: Option<String>,
    pub episode_group_id: Option<String>,
    pub chapter_index: Option<i32>,
    pub created_at: DateTime<Utc>,
    pub updated_at: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum PrepareNarrationOutcome {
    Ready(Vec<AudioEpisodeProjection>),
    LensNotFound,
    Empty,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BriefingNarrationSelection {
    Lens(String),
    AdaptedLens(String),
    ArticleTier,
    PodcastTier,
    NewsProgram,
}

#[derive(Debug, FromRow)]
struct StateRow {
    version: i32,
    masthead_title: String,
    masthead_deck: String,
}

#[derive(Debug, FromRow)]
struct SegmentRow {
    id: i64,
    created_at: NaiveDateTime,
    status: String,
    kind: String,
    interest_score: Option<i32>,
    narration_text: String,
    blocks: Value,
    source_keys: Value,
}

#[derive(Debug, FromRow)]
struct SegmentWithLensRow {
    id: i64,
    lens_id: i64,
    created_at: NaiveDateTime,
    status: String,
    narration_text: String,
    blocks: Value,
    source_keys: Value,
}

#[derive(Debug, FromRow)]
struct SegmentMetadataRow {
    id: i64,
    lens_id: i64,
    created_at: NaiveDateTime,
    source_keys: Value,
}

#[derive(Debug, FromRow)]
struct FirstRunRow {
    id: i64,
    revision: i32,
}

#[derive(Debug, FromRow)]
struct FirstRunSourceRow {
    display_name: String,
    position: i32,
    status: String,
    processed_item_count: i32,
    completed_at: Option<NaiveDateTime>,
}

#[derive(Debug, FromRow)]
struct ContentSourceRow {
    id: i64,
    content_type: String,
    url: String,
    source_url: Option<String>,
    title: Option<String>,
    source: Option<String>,
    metadata: Value,
    source_char_count: Option<i32>,
    created_at: NaiveDateTime,
    publication_date: Option<NaiveDateTime>,
}

#[derive(Debug, FromRow)]
struct NewsSourceRow {
    id: i64,
    platform: Option<String>,
    source_label: Option<String>,
    article_domain: Option<String>,
    summary_text: Option<String>,
    summary_key_points: Value,
    raw_metadata: Value,
    article_url: Option<String>,
    canonical_story_url: Option<String>,
    canonical_item_url: Option<String>,
    published_at: Option<NaiveDateTime>,
    processed_at: Option<NaiveDateTime>,
    ingested_at: NaiveDateTime,
    created_at: NaiveDateTime,
    discussion_platform: Option<String>,
    discussion_comment_count: Option<i32>,
    discussion_url: Option<String>,
    discussion_summary: Option<Value>,
    discussion_summary_status: Option<String>,
    discussion_last_refresh_status: Option<String>,
    discussion_summary_generated_at: Option<NaiveDateTime>,
    discussion_last_comments_fetched_at: Option<NaiveDateTime>,
    discussion_last_count_checked_at: Option<NaiveDateTime>,
}

#[derive(Debug, FromRow)]
struct AudioEpisodeRow {
    id: i64,
    kind: String,
    status: String,
    title: String,
    source_content_id: Option<i64>,
    source_item_ids: Value,
    source_snapshot: Value,
    script_text: Option<String>,
    audio_storage_path: Option<String>,
    duration_seconds: Option<i32>,
    error_message: Option<String>,
    episode_group_id: Option<String>,
    chapter_index: Option<i32>,
    created_at: NaiveDateTime,
    updated_at: Option<NaiveDateTime>,
}

impl From<AudioEpisodeRow> for AudioEpisodeProjection {
    fn from(row: AudioEpisodeRow) -> Self {
        Self {
            id: row.id,
            kind: row.kind,
            status: row.status,
            title: row.title,
            source_content_id: row.source_content_id,
            source_item_ids: row.source_item_ids,
            source_snapshot: row.source_snapshot,
            script_text: row.script_text,
            audio_storage_path: row.audio_storage_path,
            duration_seconds: row.duration_seconds,
            error_message: row.error_message,
            episode_group_id: row.episode_group_id,
            chapter_index: row.chapter_index,
            created_at: row.created_at.and_utc(),
            updated_at: row.updated_at.map(|value| value.and_utc()),
        }
    }
}

pub async fn load_briefing_index_validator(
    pool: &PgPool,
    user_id: i64,
) -> Result<BriefingIndexValidatorProjection, BriefingRepositoryError> {
    let version = sqlx::query_scalar::<_, Option<i32>>(
        "SELECT version FROM briefing_states WHERE user_id = $1::bigint",
    )
    .bind(user_id)
    .fetch_optional(pool)
    .await?
    .flatten()
    .unwrap_or(0);
    let first_run = sqlx::query_as::<_, FirstRunRow>(
        r#"
        SELECT id::bigint AS id, revision
        FROM onboarding_first_edition_runs
        WHERE user_id = $1::bigint AND status = 'active'
        ORDER BY id DESC
        LIMIT 1
        "#,
    )
    .bind(user_id)
    .fetch_optional(pool)
    .await?;
    let reading_experience = load_user_reading_experience(pool, user_id).await?;
    Ok(BriefingIndexValidatorProjection {
        version,
        first_run_id: first_run.as_ref().map_or(0, |run| run.id),
        first_run_revision: first_run.map_or(0, |run| run.revision),
        reading_experience,
    })
}

pub async fn load_briefing_index(
    pool: &PgPool,
    user_id: i64,
) -> Result<BriefingIndexProjection, BriefingRepositoryError> {
    let state = load_state(pool, user_id).await?;
    let reading_experience = load_user_reading_experience(pool, user_id).await?;
    let lenses = sqlx::query_as::<_, BriefingLensProjection>(
        r#"
        SELECT id::bigint AS id, key, tier, title, deck, position
        FROM briefing_lenses
        WHERE user_id = $1::bigint AND status = 'active'
        ORDER BY position, id
        "#,
    )
    .bind(user_id)
    .fetch_all(pool)
    .await?;
    let segments = if reading_experience == "briefing" {
        sqlx::query_as::<_, SegmentMetadataRow>(
            r#"
            SELECT segment.id::bigint AS id, segment.lens_id::bigint AS lens_id,
                   segment.created_at, segment.source_keys::jsonb AS source_keys
            FROM briefing_segments AS segment
            JOIN briefing_lenses AS lens ON lens.id = segment.lens_id
            WHERE segment.user_id = $1::bigint
              AND segment.status IN ('active', 'degraded')
              AND lens.tier <> 'news'
            UNION ALL
            SELECT roundup.id::bigint AS id, roundup.lens_id::bigint AS lens_id,
                   roundup.created_at, roundup.source_keys::jsonb AS source_keys
            FROM briefing_news_roundups AS roundup
            JOIN briefing_lenses AS lens ON lens.id = roundup.lens_id
            WHERE roundup.user_id = $1::bigint
              AND roundup.status IN ('active', 'degraded')
              AND lens.tier = 'news'
            "#,
        )
        .bind(user_id)
        .fetch_all(pool)
        .await?
    } else {
        sqlx::query_as::<_, SegmentMetadataRow>(
            r#"
            SELECT segment.id::bigint AS id, segment.lens_id::bigint AS lens_id,
                   segment.created_at, segment.source_keys::jsonb AS source_keys
            FROM briefing_segments AS segment
            JOIN briefing_lenses AS lens ON lens.id = segment.lens_id
            WHERE segment.user_id = $1::bigint
              AND segment.status IN ('active', 'degraded')
              AND (lens.tier <> 'news' OR segment.segment_kind = 'story_group')
            "#,
        )
        .bind(user_id)
        .fetch_all(pool)
        .await?
    }
    .into_iter()
    .map(|row| segment_metadata_from_row(&row))
    .collect::<Vec<_>>();
    let source_keys = dedupe_source_keys(
        segments
            .iter()
            .flat_map(|segment| segment.source_keys.iter().cloned()),
    );
    let read_source_keys = read_source_keys_pool(pool, user_id, &source_keys).await?;
    let pending_lens_keys = sqlx::query_scalar::<_, String>(
        r#"
        SELECT DISTINCT lens_key
        FROM briefing_pending_sources
        WHERE user_id = $1::bigint AND lens_key IS NOT NULL
        "#,
    )
    .bind(user_id)
    .fetch_all(pool)
    .await?
    .into_iter()
    .collect();
    let first_run = load_first_run(pool, user_id).await?;
    Ok(BriefingIndexProjection {
        state,
        reading_experience,
        lenses,
        segments,
        read_source_keys,
        pending_lens_keys,
        first_run,
    })
}

pub async fn load_briefing_lens_page(
    pool: &PgPool,
    user_id: i64,
    lens_key: &str,
    limit: Option<usize>,
    cursor: Option<&BriefingLensCursorProjection>,
) -> Result<Option<BriefingLensPageProjection>, BriefingRepositoryError> {
    let lens = sqlx::query_as::<_, BriefingLensProjection>(
        r#"
        SELECT id::bigint AS id, key, tier, title, deck, position
        FROM briefing_lenses
        WHERE user_id = $1::bigint AND key = $2 AND status = 'active'
        LIMIT 1
        "#,
    )
    .bind(user_id)
    .bind(lens_key)
    .fetch_optional(pool)
    .await?;
    let Some(lens) = lens else {
        return Ok(None);
    };
    if cursor.is_some_and(|cursor| cursor.lens_id != lens.id) {
        return Err(BriefingRepositoryError::CursorWrongLens);
    }
    let reading_experience = load_user_reading_experience(pool, user_id).await?;
    let use_prose_roundups = lens.tier == "news" && reading_experience == "briefing";
    let active_presentation = if lens.tier == "news" {
        reading_experience.as_str()
    } else {
        "card"
    };
    if let Some(cursor) = cursor
        && let Some(cursor_presentation) = cursor.presentation.as_deref()
        && cursor_presentation != active_presentation
    {
        return Err(BriefingRepositoryError::StaleCursor);
    }
    let metadata = if use_prose_roundups {
        sqlx::query_as::<_, SegmentMetadataRow>(
            r#"
            SELECT id::bigint AS id, lens_id::bigint AS lens_id, created_at,
                   source_keys::jsonb AS source_keys
            FROM briefing_news_roundups
            WHERE lens_id = $1::bigint AND status IN ('active', 'degraded')
            ORDER BY created_at DESC, id DESC
            "#,
        )
        .bind(lens.id)
        .fetch_all(pool)
        .await?
    } else if lens.tier == "news" {
        sqlx::query_as::<_, SegmentMetadataRow>(
            r#"
            SELECT id::bigint AS id, lens_id::bigint AS lens_id, created_at,
                   source_keys::jsonb AS source_keys
            FROM briefing_segments
            WHERE lens_id = $1::bigint
              AND segment_kind = 'story_group'
              AND status IN ('active', 'degraded')
            ORDER BY created_at DESC, id DESC
            "#,
        )
        .bind(lens.id)
        .fetch_all(pool)
        .await?
    } else {
        sqlx::query_as::<_, SegmentMetadataRow>(
            r#"
            SELECT id::bigint AS id, lens_id::bigint AS lens_id, created_at,
                   source_keys::jsonb AS source_keys
            FROM briefing_segments
            WHERE lens_id = $1::bigint AND status IN ('active', 'degraded')
            ORDER BY created_at DESC, id DESC
            "#,
        )
        .bind(lens.id)
        .fetch_all(pool)
        .await?
    }
    .into_iter()
    .map(|row| segment_metadata_from_row(&row))
    .collect::<Vec<_>>();
    let segment_count = metadata.len();
    let all_source_keys = dedupe_source_keys(
        metadata
            .iter()
            .flat_map(|segment| segment.source_keys.iter().cloned()),
    );
    let mut read_source_keys = read_source_keys_pool(pool, user_id, &all_source_keys).await?;
    let is_paged = limit.is_some() || cursor.is_some();
    let fetch_limit = if is_paged {
        limit.unwrap_or(12)
    } else {
        segment_count.max(1)
    };
    let rows = if use_prose_roundups {
        if let Some(cursor) = cursor {
            sqlx::query_as::<_, SegmentRow>(
                r#"
                SELECT id::bigint AS id, created_at, status,
                       'prose_roundup'::text AS kind, NULL::integer AS interest_score,
                       narration_text,
                       blocks::jsonb AS blocks, source_keys::jsonb AS source_keys
                FROM briefing_news_roundups
                WHERE lens_id = $1::bigint AND status IN ('active', 'degraded')
                  AND (created_at < $2 OR (created_at = $2 AND id < $3::bigint))
                ORDER BY created_at DESC, id DESC
                LIMIT $4
                "#,
            )
            .bind(lens.id)
            .bind(cursor.created_at)
            .bind(cursor.segment_id)
            .bind(i64::try_from(fetch_limit.saturating_add(1)).unwrap_or(i64::MAX))
            .fetch_all(pool)
            .await?
        } else {
            sqlx::query_as::<_, SegmentRow>(
                r#"
                SELECT id::bigint AS id, created_at, status,
                       'prose_roundup'::text AS kind, NULL::integer AS interest_score,
                       narration_text,
                       blocks::jsonb AS blocks, source_keys::jsonb AS source_keys
                FROM briefing_news_roundups
                WHERE lens_id = $1::bigint AND status IN ('active', 'degraded')
                ORDER BY created_at DESC, id DESC
                LIMIT $2
                "#,
            )
            .bind(lens.id)
            .bind(i64::try_from(fetch_limit.saturating_add(1)).unwrap_or(i64::MAX))
            .fetch_all(pool)
            .await?
        }
    } else if lens.tier == "news" {
        if let Some(cursor) = cursor {
            sqlx::query_as::<_, SegmentRow>(
                r#"
                SELECT id::bigint AS id, created_at, status,
                       segment_kind AS kind, interest_score,
                       narration_text,
                       blocks::jsonb AS blocks, source_keys::jsonb AS source_keys
                FROM briefing_segments
                WHERE lens_id = $1::bigint
                  AND segment_kind = 'story_group'
                  AND status IN ('active', 'degraded')
                  AND (created_at < $2 OR (created_at = $2 AND id < $3::bigint))
                ORDER BY created_at DESC, id DESC
                LIMIT $4
                "#,
            )
            .bind(lens.id)
            .bind(cursor.created_at)
            .bind(cursor.segment_id)
            .bind(i64::try_from(fetch_limit.saturating_add(1)).unwrap_or(i64::MAX))
            .fetch_all(pool)
            .await?
        } else {
            sqlx::query_as::<_, SegmentRow>(
                r#"
                SELECT id::bigint AS id, created_at, status,
                       segment_kind AS kind, interest_score,
                       narration_text,
                       blocks::jsonb AS blocks, source_keys::jsonb AS source_keys
                FROM briefing_segments
                WHERE lens_id = $1::bigint
                  AND segment_kind = 'story_group'
                  AND status IN ('active', 'degraded')
                ORDER BY created_at DESC, id DESC
                LIMIT $2
                "#,
            )
            .bind(lens.id)
            .bind(i64::try_from(fetch_limit.saturating_add(1)).unwrap_or(i64::MAX))
            .fetch_all(pool)
            .await?
        }
    } else if let Some(cursor) = cursor {
        sqlx::query_as::<_, SegmentRow>(
            r#"
            SELECT id::bigint AS id, created_at, status,
                   segment_kind AS kind, interest_score,
                   narration_text,
                   blocks::jsonb AS blocks, source_keys::jsonb AS source_keys
            FROM briefing_segments
            WHERE lens_id = $1::bigint AND status IN ('active', 'degraded')
              AND (created_at < $2 OR (created_at = $2 AND id < $3::bigint))
            ORDER BY created_at DESC, id DESC
            LIMIT $4
            "#,
        )
        .bind(lens.id)
        .bind(cursor.created_at)
        .bind(cursor.segment_id)
        .bind(i64::try_from(fetch_limit.saturating_add(1)).unwrap_or(i64::MAX))
        .fetch_all(pool)
        .await?
    } else {
        sqlx::query_as::<_, SegmentRow>(
            r#"
            SELECT id::bigint AS id, created_at, status,
                   segment_kind AS kind, interest_score,
                   narration_text,
                   blocks::jsonb AS blocks, source_keys::jsonb AS source_keys
            FROM briefing_segments
            WHERE lens_id = $1::bigint AND status IN ('active', 'degraded')
            ORDER BY created_at DESC, id DESC
            LIMIT $2
            "#,
        )
        .bind(lens.id)
        .bind(i64::try_from(fetch_limit.saturating_add(1)).unwrap_or(i64::MAX))
        .fetch_all(pool)
        .await?
    };
    let has_more = is_paged && rows.len() > fetch_limit;
    let mut segments = rows
        .into_iter()
        .take(fetch_limit)
        .map(segment_from_row)
        .collect::<Vec<_>>();
    let page_source_keys = dedupe_source_keys(
        segments
            .iter()
            .flat_map(|segment| segment.source_keys.iter().cloned()),
    );
    let mut sources = load_sources(pool, user_id, &page_source_keys).await?;
    if lens.tier == "news" && !use_prose_roundups {
        let extra_keys =
            attach_story_group_metadata(pool, user_id, &mut segments, &sources).await?;
        if !extra_keys.is_empty() {
            let extra_sources = load_sources(pool, user_id, &extra_keys).await?;
            sources.extend(extra_sources);
            let extra_read = read_source_keys_pool(pool, user_id, &extra_keys).await?;
            read_source_keys.extend(extra_read);
        }
    }
    Ok(Some(BriefingLensPageProjection {
        state: load_state(pool, user_id).await?,
        reading_experience,
        lens,
        segment_count,
        all_source_keys,
        read_source_keys,
        segments,
        sources,
        has_more,
    }))
}

pub async fn load_briefing_refresh_task(
    pool: &PgPool,
    user_id: i64,
    task_id: i64,
) -> Result<Option<BriefingRefreshTaskProjection>, BriefingRepositoryError> {
    let row = sqlx::query_as::<_, (String, i32)>(
        r#"
        SELECT task.status, state.version
        FROM processing_tasks AS task
        JOIN briefing_states AS state ON state.user_id = task.owner_user_id
        WHERE task.id = $1::bigint
          AND task.owner_user_id = $2::bigint
          AND task.task_type = 'briefing_refresh'
        "#,
    )
    .bind(task_id)
    .bind(user_id)
    .fetch_optional(pool)
    .await?;
    Ok(row.map(|(status, version)| BriefingRefreshTaskProjection { status, version }))
}

pub async fn has_processing_briefing_append(
    connection: &mut sqlx::PgConnection,
    user_id: i64,
) -> Result<bool, BriefingRepositoryError> {
    let dedupe_key = format!("briefing_refresh:{user_id}:append");
    Ok(sqlx::query_scalar::<_, bool>(
        r#"
        SELECT EXISTS (
            SELECT 1
            FROM processing_tasks
            WHERE owner_user_id = $1::bigint
              AND task_type = 'briefing_refresh'
              AND status = 'processing'
              AND dedupe_key = $2
        )
        "#,
    )
    .bind(user_id)
    .bind(dedupe_key)
    .fetch_one(connection)
    .await?)
}

pub async fn expedite_pending_briefing_refresh(
    transaction: &mut Transaction<'_, Postgres>,
    task_id: i64,
    available_at: DateTime<Utc>,
) -> Result<bool, BriefingRepositoryError> {
    let updated = sqlx::query(
        r#"
        UPDATE processing_tasks
        SET available_at = $2
        WHERE id = $1::bigint AND status = 'pending' AND retry_count = 0
          AND (available_at IS NULL OR available_at > $2)
        "#,
    )
    .bind(task_id)
    .bind(available_at.naive_utc())
    .execute(&mut **transaction)
    .await?
    .rows_affected();
    Ok(updated > 0)
}

pub async fn recent_briefing_dig_count(
    pool: &PgPool,
    user_id: i64,
) -> Result<i64, BriefingRepositoryError> {
    Ok(sqlx::query_scalar::<_, i64>(
        r#"
        SELECT count(*)::bigint FROM vendor_usage_records
        WHERE user_id = $1::bigint AND feature = 'briefing_dig'
          AND created_at >= timezone('UTC', now()) - interval '1 hour'
        "#,
    )
    .bind(user_id)
    .fetch_one(pool)
    .await?)
}

pub async fn record_briefing_dig_usage(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
    operation: &str,
    provider: &str,
    model: &str,
    request_id: &str,
    input_tokens: Option<i64>,
    output_tokens: Option<i64>,
    metadata: Value,
) -> Result<(), BriefingRepositoryError> {
    sqlx::query(
        r#"
        INSERT INTO vendor_usage_records (
            provider, model, feature, operation, source, request_id, user_id,
            input_tokens, output_tokens, total_tokens, metadata, created_at,
            request_count
        ) VALUES (
            $1, $2, 'briefing_dig', $3, 'api', $4, $5::bigint::integer,
            $6::bigint::integer, $7::bigint::integer,
            CASE WHEN $6::bigint IS NULL AND $7::bigint IS NULL THEN NULL
                 ELSE coalesce($6::bigint, 0) + coalesce($7::bigint, 0) END::integer,
            $8::jsonb, timezone('UTC', now()), 1
        )
        "#,
    )
    .bind(provider)
    .bind(model)
    .bind(operation)
    .bind(request_id)
    .bind(user_id)
    .bind(input_tokens)
    .bind(output_tokens)
    .bind(metadata)
    .execute(&mut **transaction)
    .await?;
    Ok(())
}

pub async fn load_briefing_narration<'e>(
    executor: impl sqlx::Executor<'e, Database = Postgres>,
    user_id: i64,
    episode_group_id: &str,
) -> Result<Vec<AudioEpisodeProjection>, BriefingRepositoryError> {
    Ok(sqlx::query_as::<_, AudioEpisodeRow>(
        r#"
        SELECT id::bigint AS id, kind, status, title,
               source_content_id::bigint AS source_content_id,
               source_item_ids::jsonb AS source_item_ids,
               source_snapshot::jsonb AS source_snapshot, script_text,
               audio_storage_path, duration_seconds, error_message,
               episode_group_id, chapter_index, created_at, updated_at
        FROM audio_episodes
        WHERE user_id = $1::bigint AND kind = 'briefing_narration'
          AND episode_group_id = $2
        ORDER BY chapter_index, id
        "#,
    )
    .bind(user_id)
    .bind(episode_group_id)
    .fetch_all(executor)
    .await?
    .into_iter()
    .map(Into::into)
    .collect())
}

async fn load_state(
    pool: &PgPool,
    user_id: i64,
) -> Result<BriefingStateProjection, BriefingRepositoryError> {
    let state = sqlx::query_as::<_, StateRow>(
        r#"
        SELECT version, masthead_title, masthead_deck
        FROM briefing_states WHERE user_id = $1::bigint
        "#,
    )
    .bind(user_id)
    .fetch_optional(pool)
    .await?;
    Ok(state.map_or_else(
        || BriefingStateProjection {
            version: 0,
            masthead_title: DEFAULT_MASTHEAD_TITLE.to_owned(),
            masthead_deck: DEFAULT_MASTHEAD_DECK.to_owned(),
        },
        |state| BriefingStateProjection {
            version: state.version,
            masthead_title: state.masthead_title,
            masthead_deck: state.masthead_deck,
        },
    ))
}

async fn load_first_run(
    pool: &PgPool,
    user_id: i64,
) -> Result<Option<BriefingFirstRunProjection>, BriefingRepositoryError> {
    let run = sqlx::query_as::<_, FirstRunRow>(
        r#"
        SELECT id::bigint AS id, revision
        FROM onboarding_first_edition_runs
        WHERE user_id = $1::bigint AND status = 'active'
        ORDER BY id DESC LIMIT 1
        "#,
    )
    .bind(user_id)
    .fetch_optional(pool)
    .await?;
    let Some(run) = run else {
        return Ok(None);
    };
    crate::first_edition_progress::reconcile_sources(&mut *pool.acquire().await?, user_id).await?;
    let still_active: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM onboarding_first_edition_runs WHERE id=$1::bigint AND status='active')")
        .bind(run.id).fetch_one(pool).await?;
    if !still_active {
        return Ok(None);
    }

    let source_rows = sqlx::query_as::<_, FirstRunSourceRow>(
        r#"
        SELECT display_name, position, status, processed_item_count, completed_at
        FROM onboarding_first_edition_sources
        WHERE run_id = $1::bigint
        ORDER BY completed_at ASC NULLS LAST, position, id
        "#,
    )
    .bind(run.id)
    .fetch_all(pool)
    .await?;
    let mut sources = Vec::new();
    for source in source_rows {
        sources.push(FirstRunSourceProjection {
            display_name: source.display_name,
            position: source.position,
            status: source.status,
            processed_item_count: source.processed_item_count.max(0),
            completed_at: source.completed_at.map(|v| v.and_utc()),
        });
    }
    let tiers = crate::first_edition_progress::tiers(pool, run.id).await?;
    let pending_news: bool = sqlx::query_scalar("SELECT NOT news_seed_settled AND (news_seeded OR EXISTS(SELECT 1 FROM onboarding_first_edition_sources s WHERE s.run_id=r.id AND s.source_kind='aggregator' AND s.processed_item_count>0)) FROM onboarding_first_edition_runs r WHERE r.id=$1::bigint")
        .bind(run.id).fetch_one(pool).await?;
    Ok(Some(BriefingFirstRunProjection {
        pending_news,
        run_id: run.id,
        revision: run.revision,
        sources,
        tiers,
    }))
}

async fn load_user_reading_experience(
    pool: &PgPool,
    user_id: i64,
) -> Result<String, BriefingRepositoryError> {
    let raw = sqlx::query_scalar::<_, Option<String>>(
        "SELECT reading_experience FROM users WHERE id = $1::bigint",
    )
    .bind(user_id)
    .fetch_optional(pool)
    .await?
    .flatten();
    Ok(match raw.as_deref() {
        Some("briefing") => "briefing".to_owned(),
        _ => "stories".to_owned(),
    })
}

fn segment_from_row(row: SegmentRow) -> BriefingSegmentProjection {
    BriefingSegmentProjection {
        id: row.id,
        created_at: row.created_at.and_utc(),
        status: row.status,
        kind: row.kind,
        interest_score: row.interest_score,
        story_group: None,
        narration_text: row.narration_text,
        blocks: row.blocks,
        source_keys: json_string_array(&row.source_keys),
    }
}

fn segment_from_parts(
    id: i64,
    created_at: NaiveDateTime,
    status: String,
    narration_text: String,
    blocks: Value,
    source_keys: &Value,
) -> BriefingSegmentProjection {
    BriefingSegmentProjection {
        id,
        created_at: created_at.and_utc(),
        status,
        kind: "card".to_owned(),
        interest_score: None,
        story_group: None,
        narration_text,
        blocks,
        source_keys: json_string_array(source_keys),
    }
}

fn segment_metadata_from_row(row: &SegmentMetadataRow) -> BriefingSegmentMetadataProjection {
    BriefingSegmentMetadataProjection {
        id: row.id,
        lens_id: row.lens_id,
        created_at: row.created_at.and_utc(),
        source_keys: json_string_array(&row.source_keys),
    }
}

pub(crate) fn parse_source_ids(source_keys: &[String]) -> (Vec<i64>, Vec<i64>) {
    let mut content_ids = BTreeSet::new();
    let mut news_ids = BTreeSet::new();
    for key in source_keys {
        let Some((kind, raw_id)) = key.split_once(':') else {
            continue;
        };
        let Ok(id) = raw_id.parse::<i64>() else {
            continue;
        };
        if id <= 0 {
            continue;
        }
        match kind {
            "content" => {
                content_ids.insert(id);
            }
            "news" => {
                news_ids.insert(id);
            }
            _ => {}
        }
    }
    (
        content_ids.into_iter().collect(),
        news_ids.into_iter().collect(),
    )
}

fn dedupe_source_keys(keys: impl IntoIterator<Item = String>) -> Vec<String> {
    let mut seen = HashSet::new();
    keys.into_iter()
        .filter(|key| seen.insert(key.clone()))
        .collect()
}

fn json_string_array(value: &Value) -> Vec<String> {
    value
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
        .map(str::to_owned)
        .collect()
}

#[derive(Debug, Error)]
pub enum BriefingRepositoryError {
    #[error("invalid Briefing narration metadata")]
    InvalidNarration(#[from] newsly_domain::InvalidNarrationMetadata),
    #[error("briefing database operation failed")]
    Sqlx(#[from] sqlx::Error),
    #[error("Briefing cursor belongs to another Lens")]
    CursorWrongLens,
    #[error("Briefing cursor anchor is no longer active")]
    StaleCursor,
}
