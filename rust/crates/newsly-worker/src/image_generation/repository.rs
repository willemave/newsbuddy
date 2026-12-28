use std::future::Future;
use std::pin::Pin;

use chrono::NaiveDateTime;
use newsly_db::content_metadata::{
    current_medium_image_url, medium_image_url, set_field, stored_image_url,
};
use newsly_providers::{ImageGenerationUsage, ImageGenerationUsageObserver};
use serde_json::{Map, Value};
use sqlx::{FromRow, PgPool, Postgres, Transaction};
use thiserror::Error;

use super::model::{
    ImageContentSnapshot, ImageFinalizationPlan, ImageTargetOutcome, PreparedImageAttempt,
};
use super::prompt::{
    build_infographic_prompt, has_generated_image, image_input_fingerprint, runtime_metadata_view,
};

pub(super) async fn load_image_snapshot(
    transaction: &mut Transaction<'_, Postgres>,
    content_id: i64,
) -> Result<Option<ImageContentSnapshot>, ImageRepositoryError> {
    Ok(sqlx::query_as::<_, ImageContentSnapshot>(
        r"
        SELECT
            id::bigint AS id,
            content_type,
            title,
            status,
            COALESCE(content_metadata, '{}'::json) AS content_metadata
        FROM contents
        WHERE id = $1::bigint
        ",
    )
    .bind(content_id)
    .fetch_optional(&mut **transaction)
    .await?)
}

/// Applies image metadata inside the queue kernel's exact-lease transaction. The caller
/// publishes already-staged local files only when this returns `Ready`, before the transaction is
/// committed. No provider work or image transformation runs while `PostgreSQL` is held.
pub(super) async fn apply_generated_image(
    transaction: &mut Transaction<'static, Postgres>,
    plan: &ImageFinalizationPlan,
) -> Result<ImageTargetOutcome, ImageRepositoryError> {
    let Some(mut content) = load_locked_content(transaction, plan.attempt.content.id).await? else {
        return Ok(ImageTargetOutcome::ContentMissing);
    };
    if content.content_type == "news" {
        return Ok(ImageTargetOutcome::ContentBecameNews);
    }
    if !plan.attempt.force && has_generated_image(&content.content_metadata) {
        return Ok(ImageTargetOutcome::AlreadyGenerated);
    }
    let current_fingerprint = build_infographic_prompt(
        &content.content_type,
        content.title.as_deref(),
        &content.content_metadata,
    )
    .map(|prompt| image_input_fingerprint(&prompt));
    if current_fingerprint.as_deref() != Some(plan.attempt.input_fingerprint.as_str()) {
        return Ok(ImageTargetOutcome::InputChanged);
    }
    if matches!(content.content_type.as_str(), "article" | "podcast")
        && !matches!(content.status.as_str(), "awaiting_image" | "completed")
    {
        return Ok(ImageTargetOutcome::InvalidStatus);
    }

    let mut metadata = metadata_map(&content.content_metadata);
    set_field(
        &mut metadata,
        "image_generated_at",
        Value::String(plan.generated_at.to_rfc3339()),
    );
    set_field(
        &mut metadata,
        "image_url",
        Value::String(plan.staged.image_url()),
    );
    set_field(
        &mut metadata,
        "thumbnail_url",
        Value::String(plan.staged.thumbnail_url()),
    );
    set_field(
        &mut metadata,
        "medium_image_url",
        Value::String(plan.staged.medium_url()),
    );
    set_field(&mut metadata, "artwork_status", Value::from("ready"));
    content.content_metadata = Value::Object(metadata);
    "completed".clone_into(&mut content.status);
    content.error_message = None;
    content.processed_at = Some(plan.generated_at.naive_utc());
    persist_locked_content(transaction, &content).await?;
    Ok(ImageTargetOutcome::Ready)
}

#[derive(Debug, FromRow)]
struct LockedImageContent {
    id: i64,
    content_type: String,
    title: Option<String>,
    status: String,
    content_metadata: Value,
    error_message: Option<String>,
    processed_at: Option<NaiveDateTime>,
}

async fn load_locked_content(
    transaction: &mut Transaction<'static, Postgres>,
    content_id: i64,
) -> Result<Option<LockedImageContent>, sqlx::Error> {
    sqlx::query_as::<_, LockedImageContent>(
        r"
        SELECT
            id::bigint AS id,
            content_type,
            title,
            status,
            COALESCE(content_metadata, '{}'::json) AS content_metadata,
            error_message,
            processed_at
        FROM contents
        WHERE id = $1::bigint
        FOR UPDATE
        ",
    )
    .bind(content_id)
    .fetch_optional(&mut **transaction)
    .await
}

async fn persist_locked_content(
    transaction: &mut Transaction<'static, Postgres>,
    content: &LockedImageContent,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        r"
        UPDATE contents
        SET
            status = $2,
            content_metadata = $3,
            error_message = $4,
            processed_at = $5,
            updated_at = timezone('UTC', clock_timestamp())
        WHERE id = $1::bigint
        ",
    )
    .bind(content.id)
    .bind(&content.status)
    .bind(&content.content_metadata)
    .bind(&content.error_message)
    .bind(content.processed_at)
    .execute(&mut **transaction)
    .await?;
    Ok(())
}

/// A stored original that has no medium image recorded for it.
#[derive(Debug)]
pub(super) struct MissingMediumImage {
    pub(super) content_id: i64,
    pub(super) image_url: String,
    pub(super) medium_url: String,
}

impl MissingMediumImage {
    fn find(content_id: i64, metadata: &Value) -> Option<Self> {
        let runtime = runtime_metadata_view(metadata);
        if current_medium_image_url(content_id, &runtime).is_some() {
            return None;
        }
        let image_url = stored_image_url(content_id, &runtime)?;
        let medium_url = medium_image_url(&image_url)?;
        Some(Self {
            content_id,
            image_url,
            medium_url,
        })
    }
}

/// One newest-first page of rows whose recorded medium does not match their original.
#[derive(Debug)]
pub(super) struct MissingMediumPage {
    pub(super) images: Vec<MissingMediumImage>,
    /// Continue below this row; `None` once every row was checked.
    pub(super) next_before_id: Option<i64>,
}

pub(super) async fn load_missing_medium_images(
    pool: &PgPool,
    before_id: i64,
) -> Result<MissingMediumPage, sqlx::Error> {
    let rows = sqlx::query_as::<_, (i64, Value)>(
        r"
        SELECT content.id::bigint, content.content_metadata
        FROM contents AS content
        CROSS JOIN LATERAL (
            SELECT
                COALESCE(
                    content.content_metadata #>> '{domain,image_url}',
                    content.content_metadata ->> 'image_url',
                    '/static/images/content/' || content.id || '.png'
                ) AS original,
                COALESCE(
                    content.content_metadata #>> '{domain,medium_image_url}',
                    content.content_metadata ->> 'medium_image_url'
                ) AS medium,
                COALESCE(
                    content.content_metadata #>> '{domain,image_generated_at}',
                    content.content_metadata ->> 'image_generated_at'
                ) AS generated_at
        ) AS image
        WHERE content.id < $1
          AND content.content_type IN ('article', 'podcast')
          AND image.generated_at IS NOT NULL
          AND image.original LIKE '/static/images/content/%.png'
          AND image.medium IS DISTINCT FROM regexp_replace(
              image.original,
              '^/static/images/content/(.*)[.]png$',
              '/static/images/medium/\1.jpg'
          )
        ORDER BY content.id DESC
        LIMIT 32
        ",
    )
    .bind(before_id)
    .fetch_all(pool)
    .await?;
    Ok(MissingMediumPage {
        next_before_id: rows.last().map(|(id, _)| *id),
        images: rows
            .iter()
            .filter_map(|(id, metadata)| MissingMediumImage::find(*id, metadata))
            .collect(),
    })
}

/// Records a converted medium image unless the row has moved on to another original.
pub(super) async fn record_medium_image(
    pool: &PgPool,
    medium: &MissingMediumImage,
) -> Result<(), sqlx::Error> {
    let mut transaction = pool.begin().await?;
    let Some(content) = load_locked_content(&mut transaction, medium.content_id).await? else {
        return Ok(());
    };
    let still_current = MissingMediumImage::find(content.id, &content.content_metadata)
        .is_some_and(|current| current.medium_url == medium.medium_url);
    if still_current {
        let mut metadata = metadata_map(&content.content_metadata);
        set_field(
            &mut metadata,
            "medium_image_url",
            Value::String(medium.medium_url.clone()),
        );
        sqlx::query("UPDATE contents SET content_metadata = $2 WHERE id = $1::bigint")
            .bind(content.id)
            .bind(Value::Object(metadata))
            .execute(&mut *transaction)
            .await?;
    }
    transaction.commit().await
}

#[derive(Debug, Clone)]
pub(super) enum ImageUsageTarget {
    Infographic(PreparedImageAttempt),
    SiteFavicon { task_id: i64, host: String },
}

impl ImageUsageTarget {
    fn task_id(&self) -> i64 {
        match self {
            Self::Infographic(attempt) => attempt.task_id,
            Self::SiteFavicon { task_id, .. } => *task_id,
        }
    }

    fn content_id(&self) -> Option<i64> {
        match self {
            Self::Infographic(attempt) => Some(attempt.content.id),
            Self::SiteFavicon { .. } => None,
        }
    }

    fn host(&self) -> Option<&str> {
        match self {
            Self::Infographic(_) => None,
            Self::SiteFavicon { host, .. } => Some(host.as_str()),
        }
    }

    const fn operation(&self) -> &'static str {
        match self {
            Self::Infographic(_) => "image_generation.infographic",
            Self::SiteFavicon { .. } => "image_generation.site_favicon",
        }
    }

    fn idempotency_key(&self, provider: &str, response_identity: &str) -> String {
        match self {
            Self::Infographic(attempt) => {
                format!("image:{}:{provider}:{response_identity}", attempt.task_id)
            }
            Self::SiteFavicon { task_id, .. } => {
                format!("favicon:{task_id}:{provider}:{response_identity}")
            }
        }
    }
}

#[derive(Debug, Clone)]
pub(super) struct DurableImageUsageObserver {
    pool: PgPool,
    target: ImageUsageTarget,
}

impl DurableImageUsageObserver {
    pub(super) fn new(pool: PgPool, target: ImageUsageTarget) -> Self {
        Self { pool, target }
    }
}

impl ImageGenerationUsageObserver for DurableImageUsageObserver {
    fn observe(
        &self,
        usage: ImageGenerationUsage,
    ) -> Pin<Box<dyn Future<Output = Result<(), String>> + Send + '_>> {
        let pool = self.pool.clone();
        let target = self.target.clone();
        Box::pin(async move {
            tokio::spawn(async move {
                let result = record_image_usage(&pool, &target, &usage).await;
                if let Err(error) = &result {
                    tracing::error!(
                        task_id = target.task_id(),
                        content_id = target.content_id(),
                        host = target.host(),
                        operation = target.operation(),
                        provider = usage.provider,
                        model = usage.model,
                        error = %error,
                        "image generation usage persistence failed"
                    );
                }
                result.map(|_| ()).map_err(|error| error.to_string())
            })
            .await
            .map_err(|error| format!("image usage persistence task failed: {error}"))?
        })
    }
}

/// Records one parsed provider response independently of image download, transformation, lease,
/// and product publication. The provider request identity makes retries idempotent.
pub(super) async fn record_image_usage(
    pool: &PgPool,
    target: &ImageUsageTarget,
    usage: &ImageGenerationUsage,
) -> Result<bool, ImageRepositoryError> {
    let mut transaction = pool.begin().await?;
    let submitted_by = match target {
        ImageUsageTarget::Infographic(attempt) => {
            let runtime = runtime_metadata_view(&attempt.content.content_metadata);
            runtime.get("submitted_by_user_id").and_then(positive_i64)
        }
        ImageUsageTarget::SiteFavicon { .. } => None,
    };
    let total_tokens = usage.total_tokens.or_else(|| {
        usage
            .input_tokens
            .zip(usage.output_tokens)
            .map(|(input, output)| input.saturating_add(output))
    });
    let reported_cost = usage
        .response_cost_usd
        .filter(|cost| cost.is_finite() && *cost >= 0.0);
    let billable_image_count = usage
        .metadata
        .get("billable_image_count")
        .and_then(Value::as_u64)
        .and_then(|count| i32::try_from(count).ok());
    let cost_usd = reported_cost;
    let cost_basis = reported_cost.map(|_| "provider_reported");
    let pricing_version = reported_cost.map(|_| "provider-response");
    let mut metadata = usage.metadata.as_object().cloned().unwrap_or_default();
    if billable_image_count.is_some() {
        metadata.insert(
            "resource_count_unit".to_owned(),
            Value::String("image".to_owned()),
        );
    }
    if cost_usd.is_none() {
        metadata.insert(
            "cost_reason".to_owned(),
            Value::from("missing_provider_cost"),
        );
    }
    match target {
        ImageUsageTarget::Infographic(attempt) => {
            metadata.insert(
                "content_type".to_owned(),
                Value::String(attempt.content.content_type.clone()),
            );
            metadata.insert(
                "input_fingerprint".to_owned(),
                Value::String(attempt.input_fingerprint.clone()),
            );
        }
        ImageUsageTarget::SiteFavicon { host, .. } => {
            metadata.insert("host".to_owned(), Value::String(host.clone()));
        }
    }
    let request_id = usage
        .request_id
        .as_deref()
        .filter(|request_id| request_id.len() <= 100);
    let response_identity = usage.request_id.as_deref().unwrap_or("missing-request-id");
    let idempotency_key = target.idempotency_key(&usage.provider, response_identity);
    let inserted = sqlx::query_scalar::<_, i64>(
        r"
        INSERT INTO vendor_usage_records (
            provider,
            model,
            feature,
            operation,
            source,
            request_id,
            task_id,
            content_id,
            user_id,
            input_tokens,
            cache_read_tokens,
            output_tokens,
            total_tokens,
            request_count,
            resource_count,
            cost_usd,
            currency,
            pricing_version,
            cost_basis,
            metadata,
            idempotency_key,
            created_at
        )
        VALUES (
            $1, $2, 'image_generation', $3, 'queue', $4,
            $5, $6,
            (SELECT id FROM users WHERE id = $7::bigint AND is_active IS TRUE),
            $8, $9, $10, $11, $12, $13, $14, 'USD', $15, $16, $17, $18,
            timezone('UTC', clock_timestamp())
        )
        ON CONFLICT (idempotency_key) WHERE idempotency_key IS NOT NULL DO NOTHING
        RETURNING id::bigint
        ",
    )
    .bind(&usage.provider)
    .bind(&usage.model)
    .bind(target.operation())
    .bind(request_id)
    .bind(target.task_id())
    .bind(target.content_id())
    .bind(submitted_by)
    .bind(usage.input_tokens.map(saturating_i32))
    .bind(usage.cache_read_tokens.map(saturating_i32))
    .bind(usage.output_tokens.map(saturating_i32))
    .bind(total_tokens.map(saturating_i32))
    .bind(saturating_i32(usage.request_count))
    .bind(billable_image_count)
    .bind(cost_usd)
    .bind(pricing_version)
    .bind(cost_basis)
    .bind(Value::Object(metadata))
    .bind(idempotency_key)
    .fetch_optional(&mut *transaction)
    .await?;
    transaction.commit().await?;
    Ok(inserted.is_some())
}

fn metadata_map(value: &Value) -> Map<String, Value> {
    value.as_object().cloned().unwrap_or_default()
}

fn positive_i64(value: &Value) -> Option<i64> {
    value.as_i64().filter(|value| *value > 0)
}

fn saturating_i32(value: i64) -> i32 {
    i32::try_from(value).unwrap_or(if value.is_negative() {
        i32::MIN
    } else {
        i32::MAX
    })
}

#[derive(Debug, Error)]
pub(super) enum ImageRepositoryError {
    #[error("image-generation persistence failed")]
    Sqlx(#[from] sqlx::Error),
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    #[test]
    fn domain_metadata_receives_image_fields_without_overwriting_processing() {
        let mut metadata = json!({
            "domain": {"summary": {"title": "Title"}},
            "processing": {"share_and_chat_requests": [1]}
        })
        .as_object()
        .unwrap()
        .clone();
        set_field(
            &mut metadata,
            "image_url",
            Value::String("/image".to_owned()),
        );
        assert_eq!(metadata["domain"]["image_url"], "/image");
        assert_eq!(metadata["image_url"], "/image");
        assert_eq!(
            metadata["processing"]["share_and_chat_requests"],
            json!([1])
        );
    }

    #[sqlx::test]
    async fn unpriced_openrouter_image_usage_preserves_missing_provider_cost_reason(pool: PgPool) {
        newsly_db::run_migrations(&pool).await.unwrap();
        let queue = newsly_queue::QueueKernel::new(pool.clone());
        let mut enqueue =
            newsly_queue::EnqueueRequest::new(newsly_queue::TaskType::ResolveSiteFavicon);
        enqueue.payload = json!({"host": "example.com"}).as_object().cloned();
        let task_id = queue.enqueue(enqueue).await.unwrap();
        let target = ImageUsageTarget::SiteFavicon {
            task_id,
            host: "example.com".to_owned(),
        };

        for (request_id, tokens) in [
            ("unpriced-with-tokens", Some((36, 4_175, 4_211))),
            ("unpriced-without-tokens", None),
        ] {
            let usage = ImageGenerationUsage {
                provider: "openrouter".to_owned(),
                model: "qwen/qwen3-embedding-8b".to_owned(),
                request_id: Some(request_id.to_owned()),
                input_tokens: tokens.map(|value| value.0),
                cache_read_tokens: Some(0),
                output_tokens: tokens.map(|value| value.1),
                total_tokens: tokens.map(|value| value.2),
                request_count: 1,
                response_cost_usd: None,
                metadata: json!({"billable_image_count": 1}),
            };
            assert!(record_image_usage(&pool, &target, &usage).await.unwrap());

            let row: (Option<f64>, Option<String>, Option<String>, Option<String>) = sqlx::query_as(
                "SELECT cost_usd, cost_basis, pricing_version, metadata::jsonb ->> 'cost_reason'
                 FROM vendor_usage_records
                 WHERE request_id = $1",
            )
            .bind(request_id)
            .fetch_one(&pool)
            .await
            .unwrap();
            assert_eq!(row.0, None);
            assert_eq!(row.1, None);
            assert_eq!(row.2, None);
            assert_eq!(row.3.as_deref(), Some("missing_provider_cost"));
        }
    }
}
