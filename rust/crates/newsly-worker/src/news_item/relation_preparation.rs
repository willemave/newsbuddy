//! Private exact-text artifacts. Source identity remains the cache authorization boundary.
use newsly_domain::{
    EmbeddingVector, EmbeddingVectorStore, RelationEmbeddingInputs, RelationEmbeddingText,
};
use newsly_providers::RelevantLink;
use sqlx::{PgConnection, Row, postgres::PgRow};

const ENCODER_VERSION: i32 = 1;
const PROVIDER: &str = "openrouter";

fn decode_vector(value: &str) -> Option<Vec<f64>> {
    let vector = serde_json::from_str::<Vec<f64>>(value).ok()?;
    newsly_domain::relation_embedding_norm(&vector, "cached").ok()?;
    Some(vector)
}

enum CachedVector {
    Missing,
    Valid(Vec<f64>),
    Invalid,
}

/// Only current authorized source identities may supply a shared exact-text vector.
/// This avoids first-document ownership churn when candidate order or membership changes.
pub(super) async fn load_vectors(
    connection: &mut PgConnection,
    texts: &[RelationEmbeddingText],
    authorized_sources: &[i64],
    model: &str,
) -> Result<Vec<Option<Vec<f64>>>, sqlx::Error> {
    if texts.is_empty() {
        return Ok(Vec::new());
    }
    let hashes = texts
        .iter()
        .map(|text| text.text_sha256.clone())
        .collect::<Vec<_>>();
    let values = sqlx::query(
        "SELECT cached.vector::text FROM unnest($1::text[]) WITH ORDINALITY requested(text_hash,position)
         LEFT JOIN LATERAL (
             SELECT vector FROM news_relation_embeddings
             WHERE news_item_id=ANY($2) AND text_hash=requested.text_hash
               AND provider=$3 AND model=$4 AND encoder_version=$5
             ORDER BY news_item_id LIMIT 1
         ) cached ON true
         ORDER BY requested.position",
    )
    .bind(&hashes)
    .bind(authorized_sources)
    .bind(PROVIDER)
    .bind(model)
    .bind(ENCODER_VERSION)
    .try_map(|row: PgRow| {
        Ok(match row.try_get::<Option<&str>, _>(0)? {
            None => CachedVector::Missing,
            Some(value) => decode_vector(value).map_or(CachedVector::Invalid, CachedVector::Valid),
        })
    })
    .fetch_all(&mut *connection)
    .await?;
    let mut vectors = Vec::with_capacity(values.len());
    for (hash, value) in hashes.into_iter().zip(values) {
        let vector = match value {
            CachedVector::Missing => None,
            CachedVector::Valid(vector) => Some(vector),
            // Only fetch additional copies if the preferred source is unusable.
            CachedVector::Invalid => sqlx::query_scalar::<_, String>(
                "SELECT vector::text FROM news_relation_embeddings
                 WHERE news_item_id=ANY($1) AND text_hash=$2
                   AND provider=$3 AND model=$4 AND encoder_version=$5
                 ORDER BY news_item_id",
            )
            .bind(authorized_sources)
            .bind(hash)
            .bind(PROVIDER)
            .bind(model)
            .bind(ENCODER_VERSION)
            .fetch_all(&mut *connection)
            .await?
            .iter()
            .find_map(|value| decode_vector(value)),
        };
        vectors.push(vector);
    }
    Ok(vectors)
}

pub(super) fn vector_store(
    texts: &[RelationEmbeddingText],
    vectors: Vec<Vec<f64>>,
) -> Result<EmbeddingVectorStore, newsly_domain::InvalidEmbeddingBundle> {
    if texts.len() != vectors.len() {
        return Err(newsly_domain::InvalidEmbeddingBundle::CountMismatch {
            expected: texts.len(),
            actual: vectors.len(),
        });
    }
    let dimensions = vectors.first().map_or(1, Vec::len);
    EmbeddingVectorStore::new(
        dimensions,
        texts
            .iter()
            .zip(vectors)
            .map(|(text, vector)| EmbeddingVector {
                id: text.id.clone(),
                text_sha256: text.text_sha256.clone(),
                vector,
            }),
    )
}

pub(super) async fn complete_vectors(
    connection: &mut PgConnection,
    inputs: &RelationEmbeddingInputs,
    model: &str,
    cached: Vec<Option<Vec<f64>>>,
    fresh: &[Vec<f64>],
) -> Result<EmbeddingVectorStore, sqlx::Error> {
    let texts = &inputs.texts;
    if texts.len() != inputs.owners.len() || texts.len() != cached.len() {
        return Err(sqlx::Error::Protocol(
            "relation preparation count mismatch".into(),
        ));
    }
    if fresh.len() != cached.iter().filter(|vector| vector.is_none()).count() {
        return Err(sqlx::Error::Protocol(
            "relation embedding response count mismatch".into(),
        ));
    }
    let mut owners = Vec::with_capacity(fresh.len());
    let mut hashes = Vec::with_capacity(fresh.len());
    let mut vectors = Vec::with_capacity(texts.len());
    for (index, vector) in cached.into_iter().enumerate() {
        if let Some(vector) = vector {
            vectors.push(vector);
        } else {
            vectors.push(fresh[owners.len()].clone());
            owners.push(inputs.owners[index]);
            hashes.push(texts[index].text_sha256.as_str());
        }
    }
    // Never persist a partial response that cannot be scored with its cached peers.
    let store =
        vector_store(texts, vectors).map_err(|error| sqlx::Error::Protocol(error.to_string()))?;
    if !fresh.is_empty() {
        save_vectors(connection, &owners, &hashes, model, fresh).await?;
    }
    Ok(store)
}

async fn save_vectors(
    connection: &mut PgConnection,
    owners: &[i64],
    hashes: &[&str],
    model: &str,
    vectors: &[Vec<f64>],
) -> Result<(), sqlx::Error> {
    let inserted = sqlx::query(
        "INSERT INTO news_relation_embeddings(news_item_id,provider,model,encoder_version,text_hash,dimensions,vector)
         SELECT source.id,$3,$4,$5,requested.text_hash,jsonb_array_length(prepared.vector),prepared.vector
         FROM unnest($1::bigint[],$2::text[]) WITH ORDINALITY requested(source_id,text_hash,position)
         JOIN news_items source ON source.id=requested.source_id
         JOIN jsonb_array_elements($6::jsonb) WITH ORDINALITY prepared(vector,position) ON prepared.position=requested.position
         ON CONFLICT DO NOTHING")
        .bind(owners)
        .bind(hashes)
        .bind(PROVIDER)
        .bind(model)
        .bind(ENCODER_VERSION)
        .bind(serde_json::json!(vectors))
        .execute(&mut *connection)
        .await?;
    if inserted.rows_affected() < owners.len() as u64 {
        repair_conflicts(connection, owners, hashes, model, vectors).await?;
    }
    // Keep storage finite per item; current batches are far below this bound.
    sqlx::query("DELETE FROM news_relation_embeddings WHERE ctid IN (SELECT ctid FROM (SELECT ctid,row_number() OVER (PARTITION BY news_item_id ORDER BY created_at DESC,text_hash) AS n FROM news_relation_embeddings WHERE news_item_id=ANY($1)) old WHERE n>1024)")
        .bind(owners).execute(connection).await?;
    Ok(())
}

// Recheck conflicts after insertion. A concurrent writer may already have repaired the row.
async fn repair_conflicts(
    connection: &mut PgConnection,
    owners: &[i64],
    hashes: &[&str],
    model: &str,
    vectors: &[Vec<f64>],
) -> Result<(), sqlx::Error> {
    let existing: Vec<(i64, String)> = sqlx::query_as(
        "SELECT requested.position, cached.vector::text
         FROM unnest($1::bigint[], $2::text[]) WITH ORDINALITY requested(id, hash, position)
         JOIN news_relation_embeddings cached ON cached.news_item_id=requested.id AND cached.text_hash=requested.hash
         WHERE cached.provider=$3 AND cached.model=$4 AND cached.encoder_version=$5",
    )
    .bind(owners)
    .bind(hashes)
    .bind(PROVIDER)
    .bind(model)
    .bind(ENCODER_VERSION)
    .fetch_all(&mut *connection)
    .await?;
    for (position, observed) in existing {
        if decode_vector(&observed).is_some() {
            continue;
        }
        let index = usize::try_from(position - 1).expect("ordinality is positive");
        sqlx::query(
            "UPDATE news_relation_embeddings SET vector=$7, dimensions=jsonb_array_length($7)
             WHERE news_item_id=$1 AND text_hash=$2 AND provider=$3 AND model=$4 AND encoder_version=$5
               AND vector=$6::text::jsonb",
        )
        .bind(owners[index])
        .bind(hashes[index])
        .bind(PROVIDER)
        .bind(model)
        .bind(ENCODER_VERSION)
        .bind(observed)
        .bind(serde_json::json!(&vectors[index]))
        .execute(&mut *connection)
        .await?;
    }
    Ok(())
}

pub(super) async fn load_links(
    connection: &mut PgConnection,
    source_id: i64,
    hash: &str,
    model: &str,
) -> Result<Option<Option<Vec<RelevantLink>>>, sqlx::Error> {
    let value: Option<serde_json::Value> = sqlx::query_scalar("SELECT result FROM news_relation_link_preparations WHERE news_item_id=$1::bigint AND input_hash=$2 AND model=$3")
        .bind(source_id).bind(hash).bind(model).fetch_optional(connection).await?;
    value
        .map(|value| {
            serde_json::from_value(value).map_err(|error| sqlx::Error::Decode(Box::new(error)))
        })
        .transpose()
}

pub(super) async fn save_links(
    connection: &mut PgConnection,
    source_id: i64,
    hash: &str,
    model: &str,
    links: Option<&[RelevantLink]>,
) -> Result<(), sqlx::Error> {
    sqlx::query("INSERT INTO news_relation_link_preparations(news_item_id,input_hash,model,result) SELECT id,$2,$3,$4 FROM news_items WHERE id=$1::bigint ON CONFLICT DO NOTHING")
        .bind(source_id).bind(hash).bind(model).bind(serde_json::json!(links)).execute(&mut *connection).await?;
    sqlx::query("DELETE FROM news_relation_link_preparations WHERE ctid IN (SELECT ctid FROM news_relation_link_preparations WHERE news_item_id=$1::bigint ORDER BY created_at DESC,input_hash OFFSET 8)")
        .bind(source_id).execute(connection).await?;
    Ok(())
}

#[sqlx::test(migrations = false)]
async fn validate_cached_and_fresh_dimensions_together_before_saving(pool: sqlx::PgPool) {
    newsly_db::run_migrations(&pool).await.unwrap();
    let source: i64 = sqlx::query_scalar(
        "INSERT INTO news_items(ingest_key, visibility_scope, status, ingested_at, created_at)
         VALUES ('mixed','global','new',now(),now()) RETURNING id::bigint",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    let inputs = RelationEmbeddingInputs {
        texts: ["first", "second", "third"]
            .map(|text| RelationEmbeddingText {
                text: text.into(),
                id: text.into(),
                text_sha256: newsly_domain::relation_embedding_key(text),
            })
            .to_vec(),
        owners: vec![source; 3],
        source_ids: vec![source],
    };
    let mut connection = pool.acquire().await.unwrap();
    let cached = vec![None, Some(vec![0.0, 1.0]), None];
    for invalid in [vec![vec![1.0]], vec![vec![1.0]; 2], vec![vec![1.0, 0.0]; 3]] {
        let result =
            complete_vectors(&mut connection, &inputs, "model", cached.clone(), &invalid).await;
        assert!(result.is_err());
    }
    assert_eq!(
        load_vectors(&mut connection, &inputs.texts, &inputs.source_ids, "model")
            .await
            .unwrap(),
        [None, None, None]
    );
    let fresh = [vec![1.0, 0.0], vec![0.3, 0.7]];
    let store = complete_vectors(&mut connection, &inputs, "model", cached, &fresh)
        .await
        .unwrap();
    assert_eq!(store.dimensions(), 2);
    assert_eq!(
        load_vectors(&mut connection, &inputs.texts, &inputs.source_ids, "model")
            .await
            .unwrap(),
        [Some(fresh[0].clone()), None, Some(fresh[1].clone())]
    );
}
