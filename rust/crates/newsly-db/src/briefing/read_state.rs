//! Canonical read state shared by the Briefing index, publication and read marks.
use std::collections::HashSet;

use sqlx::{AssertSqlSafe, PgConnection, PgPool, Postgres, Transaction};

use super::first_run::{
    ACTIVE_FIRST_RUN_PREDICATE, FIRST_RUN_NEWS_LENS_KEY, FIRST_RUN_NEWS_LIMIT,
    has_provisional_first_run_news, load_first_run_news_rows,
};
use super::{
    BriefingReadMarkProjection, BriefingRepositoryError, DEFAULT_MASTHEAD_DECK,
    DEFAULT_MASTHEAD_TITLE, parse_source_ids,
};

pub async fn mark_briefing_sources_read(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
    source_keys: &[String],
) -> Result<BriefingReadMarkProjection, BriefingRepositoryError> {
    let version = ensure_briefing_state_version(transaction, user_id).await?;
    let (content, news) = parse_source_ids(source_keys);
    let requested = source_key_strings(content, news).collect::<Vec<_>>();
    // Read retries and narration completion can refer to an edition that has already retired.
    // During an active first-edition run, visible warm aggregator news items are also owned
    // through the provisional first-run News lens before durable segments are published.
    let owned_sql = format!(
        r#"
        {cte}, requested_keys(key) AS (
            SELECT key FROM unnest($2::text[]) AS key
        ), expanded_news AS (
            SELECT requested.key AS original_key,
                   'news:' || coalesce(news.representative_news_item_id, news.id)::text AS canonical_key
            FROM requested_keys AS requested
            JOIN news_items AS news
              ON requested.key ~ '^news:[1-9][0-9]{{0,9}}$'
             AND news.id = substring(requested.key FROM 6)::bigint
        ), candidate_keys AS (
            SELECT key AS original_key, key AS lookup_key FROM requested_keys
            UNION
            SELECT original_key, canonical_key AS lookup_key FROM expanded_news
        ), lookup_list AS (
            SELECT array_agg(DISTINCT lookup_key) AS keys FROM candidate_keys
        )
        SELECT DISTINCT candidate.original_key
        FROM briefing_segments AS segment
        CROSS JOIN lookup_list
        CROSS JOIN LATERAL jsonb_array_elements_text(
            CASE WHEN jsonb_typeof(segment.source_keys) = 'array'
                 THEN segment.source_keys ELSE '[]'::jsonb END
        ) AS source(key)
        JOIN candidate_keys AS candidate ON candidate.lookup_key = source.key
        WHERE segment.user_id = $1::bigint
          AND (cardinality(lookup_list.keys) > 32 OR segment.source_keys ?| lookup_list.keys)
        UNION
        SELECT DISTINCT candidate.original_key
        FROM candidate_keys AS candidate
        JOIN news_items AS news
          ON candidate.lookup_key ~ '^news:[1-9][0-9]{{0,9}}$'
         AND news.id = substring(candidate.lookup_key FROM 6)::bigint
        WHERE news.status = 'ready'
          AND news.representative_news_item_id IS NULL
          AND {visibility}
          AND EXISTS (
              SELECT 1 FROM onboarding_first_edition_runs
              WHERE user_id = $1::bigint AND {active_run}
          )
        "#,
        cte = crate::news_visibility::SUBSCRIBED_AGGREGATORS_CTE,
        visibility = crate::news_visibility::visible_news_predicate("news"),
        active_run = ACTIVE_FIRST_RUN_PREDICATE,
    );
    let owned = sqlx::query_scalar::<_, String>(AssertSqlSafe(owned_sql))
        .bind(user_id)
        .bind(&requested)
        .fetch_all(&mut **transaction)
        .await?;
    mark_sources_locked(transaction, user_id, &owned, version).await
}

pub async fn mark_briefing_lens_read(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
    lens_key: &str,
) -> Result<Option<BriefingReadMarkProjection>, BriefingRepositoryError> {
    let version = ensure_briefing_state_version(transaction, user_id).await?;
    if lens_key == FIRST_RUN_NEWS_LENS_KEY {
        if !has_provisional_first_run_news(&mut **transaction, user_id).await? {
            return Ok(None);
        }
        let source_keys: Vec<String> =
            load_first_run_news_rows(&mut **transaction, user_id, FIRST_RUN_NEWS_LIMIT)
                .await?
                .into_iter()
                .map(|row| format!("news:{}", row.id))
                .collect();
        return mark_sources_locked(transaction, user_id, &source_keys, version)
            .await
            .map(Some);
    }
    let lens_id = sqlx::query_scalar::<_, i64>(
        r#"
        SELECT id::bigint FROM briefing_lenses
        WHERE user_id = $1::bigint AND key = $2 AND status = 'active'
        "#,
    )
    .bind(user_id)
    .bind(lens_key)
    .fetch_optional(&mut **transaction)
    .await?;
    let Some(lens_id) = lens_id else {
        return Ok(None);
    };
    // These keys already come from the user's own lens under the state lock.
    let source_keys = sqlx::query_scalar::<_, String>(
        r#"
        SELECT source.key FROM briefing_segments AS segment
        CROSS JOIN LATERAL jsonb_array_elements_text(
            CASE WHEN jsonb_typeof(segment.source_keys) = 'array'
                 THEN segment.source_keys ELSE '[]'::jsonb END
        ) AS source(key)
        WHERE segment.lens_id = $1::bigint AND segment.user_id = $2::bigint
          AND segment.status IN ('active', 'degraded')
          AND source.key ~ '^(news|content):[1-9][0-9]{0,9}$'
        "#,
    )
    .bind(lens_id)
    .bind(user_id)
    .fetch_all(&mut **transaction)
    .await?;
    mark_sources_locked(transaction, user_id, &source_keys, version)
        .await
        .map(Some)
}

pub(super) async fn read_source_keys_pool(
    pool: &PgPool,
    user_id: i64,
    source_keys: &[String],
) -> Result<HashSet<String>, sqlx::Error> {
    if source_keys.is_empty() {
        return Ok(HashSet::new());
    }
    read_source_keys(&mut *pool.acquire().await?, user_id, source_keys).await
}

pub(crate) async fn read_source_keys(
    connection: &mut PgConnection,
    user_id: i64,
    source_keys: &[String],
) -> Result<HashSet<String>, sqlx::Error> {
    let (content_ids, news_ids) = parse_source_ids(source_keys);
    let content = if content_ids.is_empty() {
        Vec::new()
    } else {
        sqlx::query_scalar::<_, i64>(
            r#"
            SELECT content_id::bigint FROM content_read_status
            WHERE user_id = $1::bigint AND content_id = ANY($2::bigint[])
            "#,
        )
        .bind(user_id)
        .bind(&content_ids)
        .fetch_all(&mut *connection)
        .await?
    };
    let news = if news_ids.is_empty() {
        Vec::new()
    } else {
        sqlx::query_scalar::<_, i64>(
            r#"
            SELECT requested.id::bigint
            FROM unnest($2::bigint[]) AS requested(id)
            JOIN news_items AS requested_news ON requested_news.id = requested.id
            WHERE EXISTS (
                SELECT 1
                FROM news_items AS member
                JOIN news_item_read_status AS read_status ON read_status.news_item_id = member.id
                WHERE read_status.user_id = $1::bigint
                  AND coalesce(member.representative_news_item_id, member.id) =
                      coalesce(requested_news.representative_news_item_id, requested_news.id)
            )
            "#,
        )
        .bind(user_id)
        .bind(&news_ids)
        .fetch_all(connection)
        .await?
    };
    Ok(source_key_strings(content, news).collect())
}

fn source_key_strings(content: Vec<i64>, news: Vec<i64>) -> impl Iterator<Item = String> {
    content
        .into_iter()
        .map(|id| format!("content:{id}"))
        .chain(news.into_iter().map(|id| format!("news:{id}")))
}

/// Ensure the user's briefing state exists and lock its current version.
///
/// # Errors
/// Returns an error when the state cannot be inserted or locked.
pub async fn ensure_briefing_state_version(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
) -> Result<i32, BriefingRepositoryError> {
    Ok(ensure_briefing_state_version_locked(transaction, user_id).await?)
}

pub(crate) async fn ensure_briefing_state_version_locked(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
) -> Result<i32, sqlx::Error> {
    sqlx::query(
        r#"
        INSERT INTO briefing_states (user_id, version, masthead_title, masthead_deck)
        VALUES ($1::bigint::integer, 0, $2, $3)
        ON CONFLICT (user_id) DO NOTHING
        "#,
    )
    .bind(user_id)
    .bind(DEFAULT_MASTHEAD_TITLE)
    .bind(DEFAULT_MASTHEAD_DECK)
    .execute(&mut **transaction)
    .await?;
    sqlx::query_scalar::<_, i32>(
        "SELECT version FROM briefing_states WHERE user_id = $1::bigint FOR UPDATE",
    )
    .bind(user_id)
    .fetch_one(&mut **transaction)
    .await
}

async fn mark_sources_locked(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
    source_keys: &[String],
    version: i32,
) -> Result<BriefingReadMarkProjection, BriefingRepositoryError> {
    let (content_ids, news_ids) = parse_source_ids(source_keys);
    let content_marked = if content_ids.is_empty() {
        0
    } else {
        sqlx::query_scalar::<_, i64>(
            r#"
            WITH inserted AS (
                INSERT INTO content_read_status (user_id, content_id, read_at, created_at)
                SELECT $1::bigint::integer, id, now(), now()
                FROM contents WHERE id = ANY($2::bigint[])
                ORDER BY id
                ON CONFLICT (user_id, content_id) DO NOTHING
                RETURNING content_id
            )
            SELECT count(*) FROM inserted
            "#,
        )
        .bind(user_id)
        .bind(&content_ids)
        .fetch_one(&mut **transaction)
        .await?
    };
    let news_marked = if news_ids.is_empty() {
        0
    } else {
        sqlx::query_scalar::<_, i64>(
            r#"
            WITH authorized AS (
                SELECT news.id, news.representative_news_item_id
                FROM news_items AS news
                WHERE news.id = ANY($2::bigint[])
            ), targets AS (
                SELECT id AS target_id FROM authorized
                UNION SELECT representative_news_item_id FROM authorized
                WHERE representative_news_item_id IS NOT NULL
            ), inserted AS (
                INSERT INTO news_item_read_status (user_id, news_item_id, read_at, created_at)
                SELECT $1::bigint::integer, target_id,
                       timezone('UTC', now()), timezone('UTC', now())
                FROM targets
                ORDER BY target_id
                ON CONFLICT (user_id, news_item_id) DO NOTHING
                RETURNING news_item_id
            )
            SELECT count(*)::bigint
            FROM inserted JOIN authorized ON authorized.id = inserted.news_item_id
            "#,
        )
        .bind(user_id)
        .bind(&news_ids)
        .fetch_one(&mut **transaction)
        .await?
    };
    // Resolve the user's canonical read set once before checking passage membership.
    let retired = sqlx::query_scalar::<_, i64>(
        r#"
        WITH read_news AS MATERIALIZED (
            SELECT DISTINCT coalesce(member.representative_news_item_id, member.id) AS canonical_id
            FROM news_item_read_status AS read_status
            JOIN news_items AS member ON member.id = read_status.news_item_id
            WHERE read_status.user_id = $1::bigint
        ), fully_read AS (
            SELECT segment.id
            FROM briefing_segments AS segment
            CROSS JOIN LATERAL jsonb_array_elements_text(
                CASE WHEN jsonb_typeof(segment.source_keys) = 'array'
                     THEN segment.source_keys ELSE '[]'::jsonb END
            ) AS source(key)
            LEFT JOIN news_items AS news ON news.id = CASE
                WHEN source.key ~ '^news:[1-9][0-9]{0,9}$' THEN substring(source.key FROM 6)::bigint
            END
            LEFT JOIN read_news ON read_news.canonical_id =
                coalesce(news.representative_news_item_id, news.id)
            LEFT JOIN content_read_status AS content_read
                ON content_read.user_id = $1::bigint AND content_read.content_id = CASE
                    WHEN source.key ~ '^content:[1-9][0-9]{0,9}$' THEN substring(source.key FROM 9)::bigint
                END
            WHERE segment.user_id = $1::bigint AND segment.status IN ('active', 'degraded')
            GROUP BY segment.id
            HAVING count(source.key) > 0 AND bool_and(CASE
                WHEN source.key LIKE 'content:%' THEN content_read.content_id IS NOT NULL
                WHEN source.key LIKE 'news:%' THEN read_news.canonical_id IS NOT NULL
                ELSE source.key IS NULL
            END)
        ), retired_segments AS (
            UPDATE briefing_segments AS segment
            SET status = 'retired', updated_at = timezone('UTC', now())
            FROM fully_read
            WHERE segment.id = fully_read.id AND segment.user_id = $1::bigint
              AND segment.status IN ('active', 'degraded')
            RETURNING segment.id
        ), fully_read_roundups AS (
            SELECT roundup.id
            FROM briefing_news_roundups AS roundup
            CROSS JOIN LATERAL jsonb_array_elements_text(
                CASE WHEN jsonb_typeof(roundup.source_keys) = 'array'
                     THEN roundup.source_keys ELSE '[]'::jsonb END
            ) AS source(key)
            LEFT JOIN news_items AS news ON news.id = CASE
                WHEN source.key ~ '^news:[1-9][0-9]{0,9}$' THEN substring(source.key FROM 6)::bigint
            END
            LEFT JOIN read_news ON read_news.canonical_id =
                coalesce(news.representative_news_item_id, news.id)
            WHERE roundup.user_id = $1::bigint AND roundup.status IN ('active', 'degraded')
            GROUP BY roundup.id
            HAVING count(source.key) > 0 AND bool_and(
                CASE WHEN source.key LIKE 'news:%' THEN read_news.canonical_id IS NOT NULL
                     ELSE source.key IS NULL END
            )
        ), retired_roundups AS (
            UPDATE briefing_news_roundups AS roundup
            SET status = 'retired', updated_at = timezone('UTC', now())
            FROM fully_read_roundups
            WHERE roundup.id = fully_read_roundups.id AND roundup.user_id = $1::bigint
              AND roundup.status IN ('active', 'degraded')
            RETURNING roundup.id
        )
        SELECT (SELECT count(*)::bigint FROM retired_segments)
             + (SELECT count(*)::bigint FROM retired_roundups)
        "#,
    )
    .bind(user_id)
    .fetch_one(&mut **transaction)
    .await?;
    let marked = content_marked.saturating_add(news_marked);
    let visible_change = marked > 0 || retired > 0;
    let next_version = if visible_change {
        sqlx::query_scalar::<_, i32>(
            r#"
            UPDATE briefing_states SET version = version + 1
            WHERE user_id = $1::bigint RETURNING version
            "#,
        )
        .bind(user_id)
        .fetch_one(&mut **transaction)
        .await?
    } else {
        version
    };
    Ok(BriefingReadMarkProjection {
        marked: usize::try_from(marked).unwrap_or(usize::MAX),
        retired: usize::try_from(retired).unwrap_or(usize::MAX),
        version: next_version,
    })
}
