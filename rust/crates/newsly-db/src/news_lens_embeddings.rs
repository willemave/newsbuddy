//! Vectors for the exact text consumed by personalized news lens assignment.
use crate::BriefingRefreshSource;
use crate::briefing_refresh::SourceNewsRow;
use sqlx::{PgConnection, Row};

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
              AND (t.payload->>'encoder_version')::integer = $4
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
    sqlx::query_scalar(
        r"SELECT EXISTS(SELECT 1 FROM processing_tasks t
        WHERE t.task_type='prepare_news_lens' AND t.payload->>'news_item_id'=$1::bigint::text
          AND t.status='failed' AND t.completed_at >= timezone('UTC',now())-interval '6 hours'
          AND t.payload->>'embedding_model'=$2 AND t.payload->>'input_hash'=$3
          AND (t.payload->>'encoder_version')::integer=$4)",
    )
    .bind(id)
    .bind(model)
    .bind(input_hash(text))
    .bind(ENCODER_VERSION)
    .fetch_one(connection)
    .await
}
