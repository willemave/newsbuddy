//! Bounded, user-scoped News admission. Provider calls never run in this repository.
use serde_json::Value;
use sqlx::{AssertSqlSafe, FromRow, PgConnection, PgPool, Postgres, Transaction};
use uuid::Uuid;

use crate::news_filter_preferences::{NewsFilterPreferenceRecord, load_current};
use crate::news_visibility::{SUBSCRIBED_AGGREGATORS_CTE, visible_news_predicate};

pub const EVALUATOR_VERSION: &str = "jev-1.16-20261216-prose-choice-v1-p90";
const EVALUATOR_MODEL: &str = "jev-1.16-20261216";
pub const CANDIDATE_LIMIT: usize = 128;

#[derive(Debug, Clone, FromRow)]
pub struct NewsFilterCandidate {
    pub news_item_id: i64,
    pub input_hash: String,
    pub title: String,
    pub summary: String,
    pub key_points: Vec<String>,
}
#[derive(Debug, Clone, Default)]
pub struct NewsFilterPass {
    pub revision: i64,
    pub unavailable: Vec<(i64, String)>,
    pub examined: bool,
    pub more_work: bool,
}
#[derive(Debug)]
pub struct NewsFilterPreparation {
    pub usage_day: chrono::NaiveDate,
    pub preference: NewsFilterPreferenceRecord,
    pub candidates: Vec<NewsFilterCandidate>,
    pub lease_token: Uuid,
    pub more_work: bool,
    pub examined: bool,
}
#[derive(Debug)]
pub struct NewsFilterStoredDecision {
    pub news_item_id: i64,
    pub input_hash: String,
    pub choice: String,
    pub no_match_probability: f64,
    pub probabilities: Value,
}
#[derive(Debug, Clone)]
pub struct NewsFilterUsage {
    pub news_item_id: i64,
    pub generation_id: Option<String>,
    pub input_tokens: u64,
    pub output_tokens: u64,
    pub cost_usd: Option<f64>,
    pub outcome: String,
}
#[derive(Debug, FromRow)]
pub struct NewsFilterListRow {
    pub news_item_id: i64,
    pub filter_status: String,
}

#[derive(Debug)]
pub struct NewsFilterListSnapshot {
    pub rows: Vec<NewsFilterListRow>,
    pub has_more: bool,
    pub news: Vec<crate::NewsItemProjection>,
}

// Match JSONB key membership for both source kinds, including historical object
// keys and string values. Callers bind the owning user as $1.
pub(crate) const PUBLISHED_SOURCE_KEYS_CTE: &str = r"published_source_keys AS (
    SELECT DISTINCT key_elem.source_key
    FROM briefing_segments AS segment
    CROSS JOIN LATERAL (
        SELECT elem AS source_key
        FROM jsonb_array_elements_text(
            CASE WHEN jsonb_typeof(segment.source_keys::jsonb) = 'array'
                 THEN segment.source_keys::jsonb
                 ELSE '[]'::jsonb END
        ) AS elem
        UNION ALL
        SELECT key AS source_key
        FROM jsonb_object_keys(
            CASE WHEN jsonb_typeof(segment.source_keys::jsonb) = 'object'
                 THEN segment.source_keys::jsonb
                 ELSE '{}'::jsonb END
        ) AS key
        UNION ALL
        SELECT segment.source_keys::jsonb #>> '{}' AS source_key
        WHERE jsonb_typeof(segment.source_keys::jsonb) = 'string'
    ) AS key_elem
    WHERE segment.user_id = $1::bigint
      AND segment.status IN ('active', 'degraded')
      AND key_elem.source_key IS NOT NULL
)";

// Set-based equivalent of news_filter_admits for a locked preference. Opening the first
// cohort and rebuilding a full edition both include published stories. Appends skip them.
// Evaluate the seven-day cutoff before hashing evidence or probing the decision cache.
pub(crate) fn admitted_news_sql(visible_news: &str) -> String {
    format!(
        r"WITH {PUBLISHED_SOURCE_KEYS_CTE}, visible_news AS ({visible_news})
        SELECT news.*
        FROM visible_news AS news
        LEFT JOIN published_source_keys AS published ON published.source_key = 'news:' || news.id::text
        WHERE (NOT $5::boolean OR ($2::boolean AND published.source_key IS NOT NULL)
               OR COALESCE(news.published_at, news.ingested_at) >= timezone('UTC', now()) - interval '7 days')
          AND CASE
            WHEN published.source_key IS NOT NULL THEN $2::boolean
            WHEN NOT $5::boolean THEN TRUE
            ELSE COALESCE((
                SELECT NOT (d.choice = 'no_match' AND d.no_match_probability >= 0.90)
                FROM news_filter_decisions d
                WHERE d.user_id = $1::bigint AND d.news_item_id = news.id
                  AND d.revision = $6::bigint AND d.evaluator_version = $7::text
                  AND d.input_hash = news_filter_input_hash(news::news_items)
            ), news.id = ANY($4::bigint[]))
          END
          AND NOT EXISTS (
              SELECT 1 FROM news_items member
              JOIN news_item_read_status reads ON reads.news_item_id = member.id
              WHERE reads.user_id = $1::bigint
                AND COALESCE(member.representative_news_item_id, member.id) = news.id
          )"
    )
}

// Static module-owned SQL fragments only; runtime values are always bound.
fn evidence_columns() -> &'static str {
    r"news.id::bigint AS news_item_id, news_filter_input_hash(news) AS input_hash,
    COALESCE(NULLIF(btrim(news.raw_metadata::jsonb #>> '{summary,title}'),''),
             NULLIF(btrim(news.raw_metadata::jsonb #>> '{article,title}'),''),
             left(btrim(news.summary_text),120),'News item') AS title,
    COALESCE(btrim(news.summary_text),'') AS summary,
    ARRAY(SELECT point.elem
          FROM jsonb_array_elements_text(
              CASE WHEN jsonb_typeof(news.summary_key_points::jsonb) = 'array'
                   THEN news.summary_key_points::jsonb
                   ELSE '[]'::jsonb END
          ) WITH ORDINALITY AS point(elem, ord)
          WHERE point.elem IS NOT NULL
          ORDER BY point.ord) AS key_points"
}

fn recent_visible_predicate() -> String {
    format!(
        r"news.status='ready' AND news.representative_news_item_id IS NULL AND {}
    AND COALESCE(news.published_at,news.ingested_at) >= timezone('UTC',now())-interval '7 days'",
        visible_news_predicate("news")
    )
}

fn candidate_predicate() -> String {
    format!(
        r"{}
    AND NOT EXISTS(SELECT 1 FROM news_item_read_status r JOIN news_items member ON member.id=r.news_item_id
        WHERE r.user_id=$1::bigint AND COALESCE(member.representative_news_item_id,member.id)=news.id)
    AND NOT EXISTS(SELECT 1 FROM published_source_keys AS published WHERE published.source_key = 'news:' || news.id::text)",
        recent_visible_predicate()
    )
}

/// User-row locking has the same order as Settings/onboarding: user, budget, Briefing state.
pub async fn lock_active_user(
    connection: &mut PgConnection,
    user_id: i64,
) -> Result<bool, sqlx::Error> {
    Ok(sqlx::query_scalar::<_, i64>(
        "SELECT id::bigint FROM users WHERE id=$1::bigint AND is_active FOR SHARE",
    )
    .bind(user_id)
    .fetch_optional(connection)
    .await?
    .is_some())
}

pub async fn prepare_refresh(
    transaction: &mut Transaction<'_, Postgres>,
    task_id: i64,
    user_id: i64,
    expected_lease: Uuid,
) -> Result<Option<NewsFilterPreparation>, sqlx::Error> {
    if !lock_active_user(transaction, user_id).await? {
        return Ok(None);
    }
    let preference = load_current(transaction, user_id).await?;
    if !preference.enabled {
        return Ok(None);
    }
    let lease_token=sqlx::query_scalar::<_,Uuid>("SELECT lease_token FROM processing_tasks WHERE id=$1::bigint AND owner_user_id=$2::bigint AND task_type='briefing_refresh' AND lease_token=$3 AND status='processing' AND lease_expires_at>timezone('UTC',clock_timestamp()) FOR SHARE")
        .bind(task_id).bind(user_id).bind(expected_lease).fetch_one(&mut **transaction).await?;
    let mut candidates:Vec<NewsFilterCandidate>=sqlx::query_as(AssertSqlSafe(format!(r"{SUBSCRIBED_AGGREGATORS_CTE}, {PUBLISHED_SOURCE_KEYS_CTE}
        SELECT {} FROM news_items news WHERE {}
        AND NOT EXISTS(SELECT 1 FROM news_filter_decisions d WHERE d.user_id=$1::bigint AND d.news_item_id=news.id
            AND d.revision=$2 AND d.input_hash=news_filter_input_hash(news) AND d.evaluator_version=$3)
        AND NOT EXISTS(SELECT 1 FROM briefing_pending_sources p WHERE p.user_id=$1::bigint AND p.source_kind='news' AND p.source_id=news.id AND p.filter_revision=$2 AND p.filter_input_hash=news_filter_input_hash(news) AND p.filter_outcome='unavailable')
        ORDER BY row_number() OVER(PARTITION BY news.platform,news.raw_metadata::jsonb #>> '{{aggregator,topic}}'
            ORDER BY COALESCE(news.published_at,news.ingested_at) DESC,news.id DESC),
            COALESCE(news.published_at,news.ingested_at) DESC,news.id DESC LIMIT 129",evidence_columns(),candidate_predicate())))
        .bind(user_id).bind(preference.revision).bind(EVALUATOR_VERSION).fetch_all(&mut **transaction).await?;
    // A retry may arrive after decisions committed but before the first cohort froze.
    // Existing cached exclusions (and old sources) still count as an examined corpus.
    let examined = if candidates.is_empty() {
        let visible = visible_news_predicate("news");
        sqlx::query_scalar::<_, bool>(AssertSqlSafe(format!(
            r"{SUBSCRIBED_AGGREGATORS_CTE}
            SELECT EXISTS(SELECT 1 FROM news_items news WHERE news.status='ready'
                AND news.representative_news_item_id IS NULL AND {visible})"
        )))
        .bind(user_id)
        .fetch_one(&mut **transaction)
        .await?
    } else {
        true
    };
    let usage_day =
        sqlx::query_scalar::<_, chrono::NaiveDate>("SELECT (now() AT TIME ZONE 'UTC')::date")
            .fetch_one(&mut **transaction)
            .await?;
    let remaining =
        reserve_background(transaction, user_id, candidates.len().min(CANDIDATE_LIMIT)).await?;
    let more_work = candidates.len() > remaining && remaining > 0;
    candidates.truncate(remaining);
    Ok(Some(NewsFilterPreparation {
        usage_day,
        preference,
        candidates,
        lease_token,
        more_work,
        examined,
    }))
}
async fn ensure_usage(connection: &mut PgConnection, user_id: i64) -> Result<(), sqlx::Error> {
    sqlx::query("INSERT INTO news_filter_daily_usage(user_id,day) VALUES($1::bigint::integer,(now() AT TIME ZONE 'UTC')::date) ON CONFLICT DO NOTHING").bind(user_id).execute(connection).await?;
    Ok(())
}
async fn reserve_background(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
    count: usize,
) -> Result<usize, sqlx::Error> {
    ensure_usage(transaction, user_id).await?;
    let used:i32=sqlx::query_scalar("SELECT background_count FROM news_filter_daily_usage WHERE user_id=$1::bigint AND day=(now() AT TIME ZONE 'UTC')::date FOR UPDATE")
        .bind(user_id).fetch_one(&mut **transaction).await?;
    let reserved = count.min(usize::try_from(500 - used).unwrap_or(0));
    sqlx::query("UPDATE news_filter_daily_usage SET background_count=background_count+$2 WHERE user_id=$1::bigint AND day=(now() AT TIME ZONE 'UTC')::date")
        .bind(user_id).bind(i32::try_from(reserved).unwrap_or(500)).execute(&mut **transaction).await?;
    Ok(reserved)
}

/// Immutable inserts cannot replace an earlier outcome. A stale identity is never read by admission.
pub async fn store_decisions(
    transaction: &mut Transaction<'_, Postgres>,
    task_id: i64,
    user_id: i64,
    preparation: &NewsFilterPreparation,
    decisions: &[NewsFilterStoredDecision],
) -> Result<bool, sqlx::Error> {
    if !lock_active_user(transaction, user_id).await? {
        return Ok(false);
    }
    let lease=sqlx::query_scalar::<_,Uuid>("SELECT lease_token FROM processing_tasks WHERE id=$1::bigint AND owner_user_id=$2::bigint AND lease_token=$3 AND status='processing' AND lease_expires_at>timezone('UTC',clock_timestamp()) FOR SHARE")
        .bind(task_id).bind(user_id).bind(preparation.lease_token).fetch_optional(&mut **transaction).await?;
    if lease.is_none() {
        return Ok(false);
    }
    if decisions.is_empty() {
        return Ok(true);
    }
    // One set-based insert per pass instead of one statement (and index probe) per decision while
    // the user row is share-locked. Stale input hashes still match no row and are skipped.
    let ids: Vec<i64> = decisions
        .iter()
        .map(|decision| decision.news_item_id)
        .collect();
    let hashes: Vec<&str> = decisions
        .iter()
        .map(|decision| decision.input_hash.as_str())
        .collect();
    let choices: Vec<&str> = decisions
        .iter()
        .map(|decision| decision.choice.as_str())
        .collect();
    let no_match: Vec<f64> = decisions
        .iter()
        .map(|decision| decision.no_match_probability)
        .collect();
    let probabilities: Vec<&Value> = decisions
        .iter()
        .map(|decision| &decision.probabilities)
        .collect();
    sqlx::query(
        r"
        INSERT INTO news_filter_decisions(
            user_id, news_item_id, revision, input_hash, evaluator_version, choice,
            no_match_probability, probabilities
        )
        SELECT $1::bigint::integer, n.id, $2, d.input_hash, $3, d.choice, d.no_match, d.probabilities
        FROM unnest($4::bigint[], $5::text[], $6::text[], $7::float8[], $8::jsonb[])
            AS d(news_item_id, input_hash, choice, no_match, probabilities)
        JOIN news_items n ON n.id = d.news_item_id
        WHERE n.status = 'ready'
          AND n.representative_news_item_id IS NULL
          AND news_filter_input_hash(n) = d.input_hash
        ON CONFLICT DO NOTHING
        ",
    )
    .bind(user_id)
    .bind(preparation.preference.revision)
    .bind(EVALUATOR_VERSION)
    .bind(&ids)
    .bind(&hashes)
    .bind(&choices)
    .bind(&no_match)
    .bind(&probabilities)
    .execute(&mut **transaction)
    .await?;
    Ok(true)
}

pub async fn load_preview_candidates(
    pool: &PgPool,
    user_id: i64,
    limit: usize,
) -> Result<Vec<NewsFilterCandidate>, sqlx::Error> {
    sqlx::query_as(AssertSqlSafe(format!(r"{SUBSCRIBED_AGGREGATORS_CTE}
        SELECT {} FROM news_items news WHERE {} ORDER BY COALESCE(news.published_at,news.ingested_at) DESC,news.id DESC LIMIT $2",
        evidence_columns(),recent_visible_predicate())))
        .bind(user_id).bind(i64::try_from(limit.min(20)).unwrap_or(20)).fetch_all(pool).await
}

pub async fn reserve_preview(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
    count: usize,
) -> Result<Option<Uuid>, sqlx::Error> {
    if count > 20 || !lock_active_user(transaction, user_id).await? {
        return Ok(None);
    }
    ensure_usage(transaction, user_id).await?;
    let token = Uuid::new_v4();
    sqlx::query_scalar("UPDATE news_filter_daily_usage SET preview_count=preview_count+$2,preview_token=$3,preview_busy_until=now()+interval '20 seconds' WHERE user_id=$1::bigint AND day=(now() AT TIME ZONE 'UTC')::date AND preview_count+$2<=200 AND (preview_busy_until IS NULL OR preview_busy_until<=now()) RETURNING preview_token")
        .bind(user_id).bind(i32::try_from(count).unwrap_or(20)).bind(token).fetch_optional(&mut **transaction).await
}
pub async fn release_preview(
    pool: &PgPool,
    user_id: i64,
    token: Uuid,
    unused: usize,
) -> Result<(), sqlx::Error> {
    sqlx::query("UPDATE news_filter_daily_usage SET preview_count=GREATEST(0,preview_count-$3),preview_token=NULL,preview_busy_until=NULL WHERE user_id=$1::bigint AND preview_token=$2")
        .bind(user_id).bind(token).bind(i32::try_from(unused.min(20)).unwrap_or(20)).execute(pool).await?;
    Ok(())
}

/// Release only slots from this exact reservation day that never dispatched an HTTP request.
pub async fn refund_background(
    connection: &mut PgConnection,
    user_id: i64,
    day: chrono::NaiveDate,
    unused: usize,
) -> Result<(), sqlx::Error> {
    sqlx::query("UPDATE news_filter_daily_usage SET background_count=GREATEST(0,background_count-$3) WHERE user_id=$1::bigint AND day=$2")
        .bind(user_id).bind(day).bind(i32::try_from(unused.min(CANDIDATE_LIMIT)).unwrap_or(128)).execute(connection).await?;
    Ok(())
}

pub async fn record_usage(
    connection: &mut PgConnection,
    user_id: i64,
    task_id: Option<i64>,
    usage: &NewsFilterUsage,
) -> Result<(), sqlx::Error> {
    let tokens = |value: u64| i32::try_from(value).unwrap_or(i32::MAX);
    sqlx::query(r"INSERT INTO vendor_usage_records(provider,model,feature,operation,source,request_id,task_id,user_id,
        request_count,input_tokens,output_tokens,total_tokens,currency,cost_usd,cost_basis,metadata,created_at)
        VALUES('typesafe',$1,'news_filter',$2,$3,$4,$5::bigint::integer,(SELECT id FROM users WHERE id=$6::bigint FOR KEY SHARE),
        1,$7,$8,$9,'USD',$10,CASE WHEN $10::numeric IS NULL THEN NULL ELSE 'provider_reported' END,$11,timezone('UTC',now()))")
        .bind(EVALUATOR_MODEL)
        .bind(if task_id.is_some(){"admission"}else{"preview"})
        .bind(if task_id.is_some(){"queue"}else{"api"}).bind(&usage.generation_id).bind(task_id).bind(user_id)
        .bind(tokens(usage.input_tokens)).bind(tokens(usage.output_tokens)).bind(tokens(usage.input_tokens.saturating_add(usage.output_tokens)))
        .bind(usage.cost_usd).bind(serde_json::json!({"news_item_id":usage.news_item_id,"outcome":usage.outcome,"reported_cost_usd":usage.cost_usd,"billing_known":usage.cost_usd.is_some()}))
        .execute(connection).await?;
    Ok(())
}

/// Reads filter statuses and canonical News projections from one repeatable-read snapshot so
/// concurrent summary rewrites cannot pair an old decision label with updated story text.
pub async fn list_news_snapshot(
    pool: &PgPool,
    user_id: i64,
    filtered: bool,
    before_id: Option<i64>,
    limit: usize,
) -> Result<NewsFilterListSnapshot, sqlx::Error> {
    let mut transaction = pool.begin().await?;
    sqlx::query("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY")
        .execute(&mut *transaction)
        .await?;
    let mut rows =
        load_list_rows(&mut transaction, user_id, filtered, before_id, limit + 1).await?;
    let has_more = rows.len() > limit;
    rows.truncate(limit);
    let ids = rows.iter().map(|row| row.news_item_id).collect::<Vec<_>>();
    let news =
        crate::content_read::find_visible_news_items_by_ids_on(&mut *transaction, user_id, &ids)
            .await
            .map_err(|crate::ContentReadRepositoryError::Sqlx(error)| error)?;
    transaction.commit().await?;
    Ok(NewsFilterListSnapshot {
        rows,
        has_more,
        news,
    })
}

async fn load_list_rows(
    connection: &mut sqlx::PgConnection,
    user_id: i64,
    filtered: bool,
    before_id: Option<i64>,
    limit: usize,
) -> Result<Vec<NewsFilterListRow>, sqlx::Error> {
    // A filtered collection starts from applicable negative decisions; don't hash all history.
    let negative_only = if filtered {
        "AND pref.enabled AND d.choice='no_match' AND d.no_match_probability>=0.90 AND COALESCE(news.published_at,news.ingested_at)>=timezone('UTC',now())-interval '7 days'"
    } else {
        ""
    };
    sqlx::query_as(AssertSqlSafe(format!(r"{SUBSCRIBED_AGGREGATORS_CTE}, {PUBLISHED_SOURCE_KEYS_CTE}, preference AS (
       SELECT revision,enabled FROM news_filter_preferences WHERE user_id=$1::bigint ORDER BY revision DESC LIMIT 1
    ), items AS (
      SELECT news.id::bigint AS news_item_id,
        CASE WHEN NOT COALESCE(pref.enabled,false) THEN 'off'
        WHEN COALESCE(news.published_at,news.ingested_at)<timezone('UTC',now())-interval '7 days' THEN 'outside_window'
        WHEN d.choice='no_match' AND d.no_match_probability>=0.90 THEN 'filtered_out'
        WHEN d.choice='match' THEN 'matched'
        WHEN d.choice IS NOT NULL THEN 'uncertain'
        WHEN p.filter_outcome='unavailable' AND p.filter_revision=pref.revision AND p.filter_input_hash=news_filter_input_hash(news) THEN 'unavailable'
        WHEN ('news:' || news.id::text) IN (SELECT source_key FROM published_source_keys) THEN 'published'
        WHEN EXISTS(SELECT 1 FROM news_item_read_status r JOIN news_items member ON member.id=r.news_item_id WHERE r.user_id=$1::bigint AND COALESCE(member.representative_news_item_id,member.id)=news.id) THEN 'read'
        WHEN EXISTS(SELECT 1 FROM news_filter_daily_usage u WHERE u.user_id=$1::bigint AND u.day=(now() AT TIME ZONE 'UTC')::date AND u.background_count>=500) THEN 'deferred'
        ELSE 'pending' END AS filter_status
      FROM news_items news LEFT JOIN preference pref ON true
      LEFT JOIN news_filter_decisions d ON d.user_id=$1::bigint AND d.news_item_id=news.id AND d.revision=pref.revision
         AND d.input_hash=news_filter_input_hash(news) AND d.evaluator_version=$4
      LEFT JOIN briefing_pending_sources p ON p.user_id=$1::bigint AND p.source_kind='news' AND p.source_id=news.id
      WHERE news.status='ready' AND news.representative_news_item_id IS NULL AND {}
        AND ($2::bigint IS NULL OR news.id<$2::bigint) {negative_only}
    ) SELECT news_item_id,filter_status FROM items WHERE NOT $3 OR filter_status='filtered_out' ORDER BY news_item_id DESC LIMIT $5",visible_news_predicate("news"))))
      .bind(user_id).bind(before_id).bind(filtered).bind(EVALUATOR_VERSION).bind(i64::try_from(limit.min(51)).unwrap_or(51)).fetch_all(connection).await
}

#[cfg(test)]
mod tests;
