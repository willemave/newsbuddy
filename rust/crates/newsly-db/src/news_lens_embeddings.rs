//! Vectors for the exact text consumed by personalized news lens assignment.
use crate::BriefingRefreshSource;
use crate::briefing_refresh::SourceNewsRow;
use sqlx::{FromRow, PgConnection, Row};

pub const ENCODER_VERSION: i32 = 1;

pub fn input_hash(text: &str) -> String {
    newsly_domain::sha256_hex(text.as_bytes())
}

#[derive(Debug, Clone)]
pub struct PreparedNewsEmbedding {
    pub news_item_id: i64,
    pub model: String,
    pub input_hash: String,
    pub update: NewsEmbeddingUpdate,
}

#[derive(Debug, Clone)]
pub enum NewsEmbeddingUpdate {
    Reuse,
    Store(Vec<f64>),
}

pub async fn load(
    connection: &mut PgConnection,
    id: i64,
    model: &str,
    text: &str,
) -> Result<Option<Vec<f64>>, sqlx::Error> {
    Ok(load_many(connection, &[(id, input_hash(text))], model)
        .await?
        .pop()
        .flatten())
}

/// One result per input position, including misses and repeated ids with different hashes.
pub async fn load_many(
    connection: &mut PgConnection,
    items: &[(i64, String)],
    model: &str,
) -> Result<Vec<Option<Vec<f64>>>, sqlx::Error> {
    let mut vectors = Vec::with_capacity(items.len());
    // Bound temporary JSON buffers during a full rebuild.
    for batch in items.chunks(128) {
        let (ids, hashes): (Vec<_>, Vec<_>) =
            batch.iter().map(|(id, hash)| (*id, hash.as_str())).unzip();
        // The table CHECK enforces the vector length. Rechecking here can detoast
        // every vector for the model before the join discards unrelated inputs.
        let rows = sqlx::query(
            r"
            SELECT emb.vector::text
            FROM unnest($1::bigint[], $2::text[]) WITH ORDINALITY AS wanted(id, input_hash, position)
            LEFT JOIN news_lens_embeddings AS emb
              ON emb.news_item_id = wanted.id
             AND emb.input_hash = wanted.input_hash
             AND emb.model = $3
             AND emb.encoder_version = $4
            ORDER BY wanted.position
            ",
        )
        .bind(&ids)
        .bind(&hashes)
        .bind(model)
        .bind(ENCODER_VERSION)
        .try_map(|row: sqlx::postgres::PgRow| {
            Ok(row.try_get::<Option<&str>, _>(0)?.and_then(decode_vector))
        })
        .fetch_all(&mut *connection)
        .await?;
        vectors.extend(rows);
    }
    Ok(vectors)
}

pub(crate) fn decode_vector(json: &str) -> Option<Vec<f64>> {
    let vector = serde_json::from_str::<Vec<f64>>(json).ok()?;
    newsly_domain::news_embedding_norm(&vector).map(|_| vector)
}

pub async fn save(
    connection: &mut PgConnection,
    embedding: &PreparedNewsEmbedding,
) -> Result<bool, sqlx::Error> {
    let Some(source) = source(connection, embedding.news_item_id).await? else {
        return Ok(false);
    };
    if input_hash(&source.embedding_text()) != embedding.input_hash {
        return Ok(false);
    }
    let NewsEmbeddingUpdate::Store(vector) = &embedding.update else {
        // Only a verified cache hit can refresh the timestamp without replacing the vector.
        let touched = sqlx::query(
            "UPDATE news_lens_embeddings SET checked_at=now()
             WHERE news_item_id=$1::bigint AND model=$2 AND input_hash=$3 AND encoder_version=$4",
        )
        .bind(embedding.news_item_id)
        .bind(&embedding.model)
        .bind(&embedding.input_hash)
        .bind(ENCODER_VERSION)
        .execute(connection)
        .await?;
        return Ok(touched.rows_affected() == 1);
    };
    if newsly_domain::news_embedding_norm(vector).is_none() {
        return Ok(false);
    }
    let dimensions = i32::try_from(vector.len()).map_err(|e| sqlx::Error::Decode(Box::new(e)))?;
    sqlx::query("INSERT INTO news_lens_embedding_models(model,dimensions) VALUES ($1,$2) ON CONFLICT DO NOTHING")
        .bind(&embedding.model).bind(dimensions).execute(&mut *connection).await?;
    sqlx::query("INSERT INTO news_lens_embeddings (news_item_id, model, input_hash, encoder_version, dimensions, vector) VALUES ($1::bigint::integer,$2,$3,$4,$5,$6) ON CONFLICT (news_item_id,model) DO UPDATE SET input_hash=EXCLUDED.input_hash, encoder_version=EXCLUDED.encoder_version, dimensions=EXCLUDED.dimensions, vector=EXCLUDED.vector, checked_at=now()")
        .bind(embedding.news_item_id).bind(&embedding.model).bind(&embedding.input_hash).bind(ENCODER_VERSION).bind(dimensions).bind(sqlx::types::Json(vector)).execute(connection).await?;
    Ok(true)
}

pub async fn source(
    connection: &mut PgConnection,
    id: i64,
) -> Result<Option<BriefingRefreshSource>, sqlx::Error> {
    let row = sqlx::query_as::<_, SourceNewsRow>("SELECT id::bigint, summary_text, summary_key_points::jsonb, raw_metadata::jsonb, article_url, canonical_story_url, canonical_item_url, published_at, processed_at, ingested_at, created_at FROM news_items WHERE id = $1::bigint AND status = 'ready' AND representative_news_item_id IS NULL")
        .bind(id).fetch_optional(connection).await?;
    Ok(row.map(|r| crate::briefing_refresh::sources::source_from_news(&r)))
}

#[derive(FromRow)]
struct ScheduledStory {
    #[sqlx(flatten)]
    story: SourceNewsRow,
    observed_at: chrono::NaiveDateTime,
}

#[derive(Debug)]
pub struct ScheduledPreparations {
    pub considered: usize,
    pub missing: Vec<(i64, String)>,
}

/// A poll can change the source timestamp without changing any encoder input.
/// Only the embedding worker may publish a vector or settle a waiting refresh.
pub async fn scheduled_preparations(
    connection: &mut PgConnection,
    model: &str,
) -> Result<ScheduledPreparations, sqlx::Error> {
    // A retry can fail after an edit, and a routine poll can touch an unchanged
    // story. Scan past likely failures, then cap delivery after exact hash checks.
    const DELIVERY_LIMIT: usize = 128;
    const SCAN_LIMIT: i64 = 512;
    let rows = sqlx::query_as::<_, ScheduledStory>(
        r"
        SELECT n.id::bigint, n.summary_text, n.summary_key_points, n.raw_metadata,
               n.article_url, n.canonical_story_url, n.canonical_item_url,
               n.published_at, n.processed_at, n.ingested_at, n.created_at,
               COALESCE(n.updated_at, n.created_at) AS observed_at
        FROM news_items n
        WHERE n.status = 'ready' AND n.visibility_scope = 'global'
          AND n.representative_news_item_id IS NULL
          AND COALESCE(n.published_at, n.ingested_at) > timezone('UTC', now()) - interval '7 days'
          AND NOT EXISTS (
              SELECT 1 FROM news_lens_embeddings e
              WHERE e.news_item_id = n.id AND e.model = $1 AND e.encoder_version = $2
                AND timezone('UTC', e.checked_at) >= COALESCE(n.updated_at, n.created_at)
          )
        -- Null first for no failure, then possible edits since enqueue, then
        -- likely unchanged failures. Timestamps only rank the bounded scan.
        ORDER BY (
            SELECT max(t.created_at) >= COALESCE(n.updated_at, n.created_at)
            FROM processing_tasks t
            WHERE t.task_type = 'prepare_news_lens' AND t.status = 'failed'
              AND t.payload->>'news_item_id' = n.id::text AND t.payload->>'embedding_model' = $1
              AND t.payload->>'encoder_version' = $2::integer::text
              AND t.completed_at >= timezone('UTC', now()) - interval '6 hours'
        ) NULLS FIRST, n.ingested_at DESC, n.id DESC
        LIMIT $3
        ",
    )
    .bind(model)
    .bind(ENCODER_VERSION)
    .bind(SCAN_LIMIT)
    .fetch_all(&mut *connection)
    .await?;
    let considered = rows.len();
    let (inputs, observed): (Vec<_>, Vec<_>) = rows
        .into_iter()
        .map(|row| {
            let source = crate::briefing_refresh::sources::source_from_news(&row.story);
            let input = (source.id, input_hash(&source.embedding_text()));
            (input, row.observed_at)
        })
        .unzip();
    let cached = load_many(connection, &inputs, model).await?;
    let mut missing = Vec::new();
    let mut ids = Vec::new();
    let mut hashes = Vec::new();
    let mut times = Vec::new();
    for ((input, version), vector) in inputs.into_iter().zip(observed).zip(cached) {
        if vector.is_some() {
            ids.push(input.0);
            hashes.push(input.1);
            times.push(version);
        } else {
            missing.push(input);
        }
    }
    if !ids.is_empty() {
        // This advisory freshness check must not wait for a publishing worker.
        // Only advance to the version we read, so concurrent edits stay eligible.
        sqlx::query(
            r"
            WITH verified AS (
                SELECT e.news_item_id, timezone('UTC', v.observed_at) AS seen
                FROM unnest($1::bigint[], $2::text[], $3::timestamp[]) v(id, hash, observed_at)
                JOIN news_lens_embeddings e ON e.news_item_id = v.id AND e.input_hash = v.hash
                WHERE e.model = $4 AND e.encoder_version = $5
                  AND e.checked_at < timezone('UTC', v.observed_at)
                FOR NO KEY UPDATE OF e SKIP LOCKED
            )
            UPDATE news_lens_embeddings e SET checked_at = verified.seen
            FROM verified WHERE e.news_item_id = verified.news_item_id AND e.model = $4
            ",
        )
        .bind(ids)
        .bind(hashes)
        .bind(times)
        .bind(model)
        .bind(ENCODER_VERSION)
        .execute(&mut *connection)
        .await?;
    }
    let failed = preparation_failed_many(connection, &missing, model).await?;
    missing.retain(|(id, _)| !failed.contains(id));
    missing.truncate(DELIVERY_LIMIT);
    Ok(ScheduledPreparations {
        considered,
        missing,
    })
}

pub async fn record_usage<'executor, E>(
    executor: E,
    task_id: i64,
    user_id: Option<i64>,
    usage: &crate::BriefingLensAssignmentUsage,
) -> Result<(), sqlx::Error>
where
    E: sqlx::Executor<'executor, Database = sqlx::Postgres>,
{
    fn tokens(n: u64) -> i32 {
        i32::try_from(n).unwrap_or(i32::MAX)
    }
    let total_tokens = usage
        .usage
        .input_tokens
        .saturating_add(usage.usage.output_tokens);
    sqlx::query(
        r#"
            INSERT INTO vendor_usage_records (
                provider, model, feature, operation, source, request_id, task_id, user_id,
                request_count, input_tokens, cache_read_tokens, cache_write_tokens,
                output_tokens, total_tokens, currency, metadata, created_at
            )
            VALUES (
                $1, $2, $3, $4, 'queue', $5, $6::bigint::integer, $7::bigint::integer,
                $8, $9, $10, $11, $12, $13, 'USD', '{}'::jsonb,
                timezone('UTC', clock_timestamp())
            )
            "#,
    )
    .bind(&usage.provider)
    .bind(&usage.model)
    .bind(&usage.feature)
    .bind(&usage.operation)
    .bind(&usage.provider_response_id)
    .bind(task_id)
    .bind(user_id)
    .bind(tokens(usage.usage.request_count))
    .bind(tokens(usage.usage.input_tokens))
    .bind(tokens(usage.usage.cached_input_tokens))
    .bind(tokens(usage.usage.cache_write_tokens))
    .bind(tokens(usage.usage.output_tokens))
    .bind(tokens(total_tokens))
    .execute(executor)
    .await?;
    Ok(())
}

pub async fn preparation_failed_many(
    connection: &mut PgConnection,
    items: &[(i64, String)],
    model: &str,
) -> Result<std::collections::HashSet<i64>, sqlx::Error> {
    if items.is_empty() {
        return Ok(std::collections::HashSet::new());
    }
    let ids = items.iter().map(|(id, _)| *id).collect::<Vec<_>>();
    let hashes = items
        .iter()
        .map(|(_, hash)| hash.as_str())
        .collect::<Vec<_>>();
    let rows = sqlx::query_scalar::<_, i64>(
        r"
        SELECT DISTINCT wanted.news_item_id
        FROM unnest($1::bigint[], $2::text[]) AS wanted(news_item_id, input_hash)
        WHERE EXISTS (
            SELECT 1 FROM processing_tasks t
            WHERE t.task_type = 'prepare_news_lens'
              AND t.payload->>'news_item_id' = wanted.news_item_id::text
              AND t.status = 'failed'
              AND t.completed_at >= timezone('UTC', now()) - interval '6 hours'
              AND t.payload->>'embedding_model' = $3
              AND t.payload->>'input_hash' = wanted.input_hash
              AND t.payload->>'encoder_version' = $4::integer::text
        )
        ",
    )
    .bind(&ids)
    .bind(&hashes)
    .bind(model)
    .bind(ENCODER_VERSION)
    .fetch_all(connection)
    .await?;
    Ok(rows.into_iter().collect())
}

/// A terminal preparation failure for unchanged source state is not automatically replayed.
pub async fn preparation_failed(
    connection: &mut PgConnection,
    id: i64,
    model: &str,
    text: &str,
) -> Result<bool, sqlx::Error> {
    let failed = preparation_failed_many(connection, &[(id, input_hash(text))], model).await?;
    Ok(failed.contains(&id))
}
