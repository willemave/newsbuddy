//! Provisional first-edition run state and warm-aggregator News lens projection.

use chrono::NaiveDateTime;
use serde_json::json;
use sqlx::{AssertSqlSafe, Executor, FromRow, PgPool, Postgres};

use super::{
    BriefingFirstRunProjection, BriefingLensCursorProjection, BriefingLensPageProjection,
    BriefingLensProjection, BriefingRepositoryError, BriefingSegmentProjection,
    BriefingStoryGroupProjection, FirstRunSourceProjection, load_state,
    load_user_reading_experience, read_source_keys_pool,
};
use crate::briefing::source_loading::load_sources;

/// Provisional News lens exposed during an active first-edition run before
/// `briefing_refresh` publishes the user's first durable News lens.
pub const FIRST_RUN_NEWS_LENS_KEY: &str = "news-first-run";
/// Synthetic lens ID carried in `news-first-run` pagination cursors.
pub const FIRST_RUN_NEWS_LENS_ID: i64 = -1;
pub(crate) const FIRST_RUN_NEWS_LIMIT: i64 = 40;
pub(crate) const ACTIVE_FIRST_RUN_PREDICATE: &str =
    "status = 'active' AND started_at >= timezone('UTC', now()) - interval '24 hours'";

#[derive(Debug, FromRow)]
pub(super) struct FirstRunRow {
    pub id: i64,
    pub revision: i32,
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
pub(super) struct FirstRunNewsRow {
    pub id: i64,
    pub sort_at: NaiveDateTime,
}

pub(super) async fn load_first_run(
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
    let still_active: bool = sqlx::query_scalar(AssertSqlSafe(format!(
        "SELECT EXISTS(SELECT 1 FROM onboarding_first_edition_runs WHERE id = $1::bigint AND {ACTIVE_FIRST_RUN_PREDICATE})"
    )))
    .bind(run.id)
    .fetch_one(pool)
    .await?;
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
    let mut sources = Vec::with_capacity(source_rows.len());
    for source in source_rows {
        sources.push(FirstRunSourceProjection {
            display_name: source.display_name,
            position: source.position,
            status: source.status,
            processed_item_count: source.processed_item_count.max(0),
            completed_at: source.completed_at.map(|value| value.and_utc()),
        });
    }
    let tiers = crate::first_edition_progress::tiers(pool, run.id).await?;
    let pending_news: bool = sqlx::query_scalar(
        "SELECT NOT news_seed_settled AND (news_seeded OR EXISTS(SELECT 1 FROM onboarding_first_edition_sources s WHERE s.run_id=r.id AND s.source_kind='aggregator' AND s.processed_item_count>0)) FROM onboarding_first_edition_runs r WHERE r.id=$1::bigint",
    )
    .bind(run.id)
    .fetch_one(pool)
    .await?;
    Ok(Some(BriefingFirstRunProjection {
        pending_news,
        run_id: run.id,
        revision: run.revision,
        sources,
        tiers,
    }))
}

pub(super) fn first_run_news_lens() -> BriefingLensProjection {
    BriefingLensProjection {
        id: FIRST_RUN_NEWS_LENS_ID,
        key: FIRST_RUN_NEWS_LENS_KEY.to_owned(),
        tier: "news".to_owned(),
        title: "News".to_owned(),
        deck: "Headlines from your feeds.".to_owned(),
        position: -1,
    }
}

/// Returns whether the provisional `news-first-run` lens should be exposed for `user_id`:
/// requires a non-expired active first-edition run, no active durable `news` lens yet, and
/// at least one visible ready news item, pending news seed, or in-flight aggregator source.
pub(crate) async fn has_provisional_first_run_news<'e>(
    executor: impl Executor<'e, Database = Postgres>,
    user_id: i64,
) -> Result<bool, sqlx::Error> {
    let sql = format!(
        r#"
        {cte}
        SELECT EXISTS (
            SELECT 1
            FROM onboarding_first_edition_runs AS run
            WHERE run.user_id = $1::bigint
              AND run.status = 'active'
              AND run.started_at >= timezone('UTC', now()) - interval '24 hours'
              AND (
                  (NOT run.news_seed_settled AND (
                      run.news_seeded
                      OR EXISTS (
                          SELECT 1 FROM onboarding_first_edition_sources AS source
                          WHERE source.run_id = run.id
                            AND source.source_kind = 'aggregator'
                            AND source.processed_item_count > 0
                      )
                  ))
                  OR EXISTS (
                      SELECT 1 FROM onboarding_first_edition_sources AS source
                      WHERE source.run_id = run.id
                        AND source.source_kind = 'aggregator'
                        AND source.status NOT IN ('processed', 'unavailable')
                  )
                  OR EXISTS (
                      SELECT 1 FROM news_items AS news
                      WHERE news.status = 'ready'
                        AND news.representative_news_item_id IS NULL
                        AND {visibility}
                  )
              )
        ) AND NOT EXISTS (
            SELECT 1 FROM briefing_lenses
            WHERE user_id = $1::bigint AND tier = 'news' AND status = 'active'
        )
        "#,
        cte = crate::news_visibility::SUBSCRIBED_AGGREGATORS_CTE,
        visibility = crate::news_visibility::visible_news_predicate("news"),
    );
    sqlx::query_scalar::<_, bool>(AssertSqlSafe(sql))
        .bind(user_id)
        .fetch_one(executor)
        .await
}

pub(super) async fn load_first_run_news_rows<'e>(
    executor: impl Executor<'e, Database = Postgres>,
    user_id: i64,
    limit: i64,
) -> Result<Vec<FirstRunNewsRow>, sqlx::Error> {
    let sql = format!(
        r#"
        {cte}
        SELECT news.id::bigint AS id,
               COALESCE(news.published_at, news.ingested_at) AS sort_at
        FROM news_items AS news
        WHERE news.status = 'ready'
          AND news.representative_news_item_id IS NULL
          AND {visibility}
        ORDER BY COALESCE(news.published_at, news.ingested_at) DESC, news.id DESC
        LIMIT $2
        "#,
        cte = crate::news_visibility::SUBSCRIBED_AGGREGATORS_CTE,
        visibility = crate::news_visibility::visible_news_predicate("news"),
    );
    sqlx::query_as::<_, FirstRunNewsRow>(AssertSqlSafe(sql))
        .bind(user_id)
        .bind(limit)
        .fetch_all(executor)
        .await
}

pub(super) async fn load_first_run_news_lens_page(
    pool: &PgPool,
    user_id: i64,
    limit: Option<usize>,
    cursor: Option<&BriefingLensCursorProjection>,
) -> Result<Option<BriefingLensPageProjection>, BriefingRepositoryError> {
    if !has_provisional_first_run_news(pool, user_id).await? {
        return Ok(None);
    }
    if cursor.is_some_and(|cursor| cursor.lens_id != FIRST_RUN_NEWS_LENS_ID) {
        return Err(BriefingRepositoryError::CursorWrongLens);
    }
    let reading_experience = load_user_reading_experience(pool, user_id).await?;
    if let Some(cursor) = cursor
        && let Some(cursor_presentation) = cursor.presentation.as_deref()
        && cursor_presentation != reading_experience.as_str()
    {
        return Err(BriefingRepositoryError::StaleCursor);
    }
    let all_rows = load_first_run_news_rows(pool, user_id, FIRST_RUN_NEWS_LIMIT).await?;
    let segment_count = all_rows.len();
    let all_source_keys: Vec<String> = all_rows
        .iter()
        .map(|row| format!("news:{}", row.id))
        .collect();
    let read_source_keys = read_source_keys_pool(pool, user_id, &all_source_keys).await?;
    let filtered: Vec<&FirstRunNewsRow> = if let Some(cursor) = cursor {
        all_rows
            .iter()
            .filter(|row| {
                row.sort_at < cursor.created_at
                    || (row.sort_at == cursor.created_at && row.id < cursor.segment_id)
            })
            .collect()
    } else {
        all_rows.iter().collect()
    };
    let is_paged = limit.is_some() || cursor.is_some();
    let fetch_limit = if is_paged {
        limit.unwrap_or(12)
    } else {
        segment_count.max(1)
    };
    let has_more = is_paged && filtered.len() > fetch_limit;
    let page_rows: Vec<&FirstRunNewsRow> = filtered.into_iter().take(fetch_limit).collect();
    let page_source_keys: Vec<String> = page_rows
        .iter()
        .map(|row| format!("news:{}", row.id))
        .collect();
    let sources = load_sources(pool, user_id, &page_source_keys).await?;
    let segments = page_rows
        .into_iter()
        .filter_map(|row| {
            let source_key = format!("news:{}", row.id);
            if !sources.contains_key(&source_key) {
                return None;
            }
            let published_at = row.sort_at.and_utc();
            Some(BriefingSegmentProjection {
                id: row.id,
                created_at: published_at,
                status: "active".to_owned(),
                kind: "story_group".to_owned(),
                story_group: Some(BriefingStoryGroupProjection {
                    lead_source_key: source_key.clone(),
                    related_source_keys: Vec::new(),
                    source_count: 1,
                    newest_published_at: published_at,
                }),
                interest_score: None,
                narration_text: String::new(),
                blocks: json!([]),
                source_keys: vec![source_key],
            })
        })
        .collect();
    Ok(Some(BriefingLensPageProjection {
        state: load_state(pool, user_id).await?,
        reading_experience,
        lens: first_run_news_lens(),
        segment_count,
        all_source_keys,
        read_source_keys,
        segments,
        sources,
        has_more,
    }))
}
