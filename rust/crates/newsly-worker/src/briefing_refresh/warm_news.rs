use super::BriefingRefreshWorkerServices;
use crate::{
    HandlerExecution, HandlerFinalizerFuture, HandlerFuture, LeaseHealth, TaskFinalizer,
    TaskFinalizerResult, TaskHandler,
};
use newsly_db::news_lens_embeddings::{self, NewsEmbeddingUpdate, PreparedNewsEmbedding};
use newsly_queue::{EnqueueRequest, OwnedWorkPlan, TaskResult, TaskType};
use sqlx::{Postgres, Transaction};
use std::sync::Arc;

#[derive(Debug)]
pub struct PrepareNewsLensHandler {
    services: Arc<BriefingRefreshWorkerServices>,
}
impl PrepareNewsLensHandler {
    pub fn new(services: Arc<BriefingRefreshWorkerServices>) -> Self {
        Self { services }
    }
}
impl TaskHandler for PrepareNewsLensHandler {
    fn task_type(&self) -> TaskType {
        TaskType::PrepareNewsLens
    }
    fn execute(&self, plan: Arc<OwnedWorkPlan>, _lease: LeaseHealth) -> HandlerFuture<'_> {
        Box::pin(async move {
            match prepare(&self.services, &plan).await {
                Ok(Preparation::Ready(embedding)) => HandlerExecution::with_finalizer(
                    TaskResult::ok(),
                    EmbeddingFinalizer { embedding },
                ),
                Ok(Preparation::Checkpoint { model, input_hash }) => {
                    HandlerExecution::with_finalizer(
                        TaskResult::defer(0),
                        InputCheckpoint {
                            task_id: plan.task_id,
                            model,
                            input_hash,
                        },
                    )
                }
                Ok(Preparation::Absent) => HandlerExecution::from_result(TaskResult::ok()),
                Err(error) => HandlerExecution::from_result(TaskResult::fail(
                    Some(format!(
                        "news lens preparation ({}) failed: {error}",
                        self.services.gateway.embedding_model()
                    )),
                    true,
                )),
            }
        })
    }
}

enum Preparation {
    Absent,
    Checkpoint { model: String, input_hash: String },
    Ready(PreparedNewsEmbedding),
}

#[derive(Debug)]
struct InputCheckpoint {
    task_id: i64,
    model: String,
    input_hash: String,
}
impl TaskFinalizer for InputCheckpoint {
    fn apply<'a>(
        &'a self,
        tx: &'a mut Transaction<'static, Postgres>,
    ) -> HandlerFinalizerFuture<'a> {
        Box::pin(async move {
            sqlx::query("UPDATE processing_tasks SET payload=(payload::jsonb || jsonb_build_object('embedding_model',$2::text,'input_hash',$3::text,'encoder_version',$4::integer))::json WHERE id=$1::bigint")
                .bind(self.task_id).bind(&self.model).bind(&self.input_hash).bind(news_lens_embeddings::ENCODER_VERSION).execute(&mut **tx).await?;
            Ok(TaskFinalizerResult::Keep)
        })
    }
}

async fn prepare(
    services: &BriefingRefreshWorkerServices,
    plan: &OwnedWorkPlan,
) -> Result<Preparation, Box<dyn std::error::Error + Send + Sync>> {
    let id = plan
        .payload
        .get("news_item_id")
        .and_then(serde_json::Value::as_i64)
        .ok_or("missing news item")?;
    let model = services.gateway.embedding_model().to_owned();
    let text = {
        let mut connection = services.pool.acquire().await?;
        let Some(source) = news_lens_embeddings::source(&mut connection, id).await? else {
            return Ok(Preparation::Absent);
        };
        let text = source.embedding_text();
        if news_lens_embeddings::load(&mut connection, id, &model, &text)
            .await?
            .is_some()
        {
            return Ok(Preparation::Ready(PreparedNewsEmbedding {
                news_item_id: id,
                model,
                input_hash: news_lens_embeddings::input_hash(&text),
                update: NewsEmbeddingUpdate::Reuse,
            }));
        }
        if news_lens_embeddings::preparation_failed(&mut connection, id, &model, &text).await? {
            return Ok(Preparation::Absent);
        }
        let hash = news_lens_embeddings::input_hash(&text);
        if plan
            .payload
            .get("input_hash")
            .and_then(serde_json::Value::as_str)
            != Some(hash.as_str())
            || plan
                .payload
                .get("embedding_model")
                .and_then(serde_json::Value::as_str)
                != Some(model.as_str())
            || plan
                .payload
                .get("encoder_version")
                .and_then(serde_json::Value::as_i64)
                != Some(i64::from(news_lens_embeddings::ENCODER_VERSION))
        {
            return Ok(Preparation::Checkpoint {
                model,
                input_hash: hash,
            });
        }
        text
    };
    let mut batch = services.gateway.embed(std::slice::from_ref(&text)).await?;
    // Billing observations are independent of source freshness and queue ownership.
    let recorder = crate::agent_usage::AgentUsageRecorder::new(
        services.pool.clone(),
        crate::agent_usage::AgentUsageAttribution {
            operation: "news.prepare_lens_embedding".into(),
            source: "queue".into(),
            task_id: plan.task_id,
            content_id: None,
            session_id: None,
            message_id: None,
            user_id: None,
        },
    );
    recorder.record(newsly_agent_runtime::AgentModelUsageObservation {
        run_id: uuid::Uuid::new_v4(),
        sequence: 1,
        feature: "news_lens_preparation".into(),
        provider: super::EMBEDDING_PROVIDER.into(),
        model: batch.model,
        endpoint: "embeddings".into(),
        response_id: batch.provider_response_id,
        provider_request_id: None,
        requested_service_tier: None,
        processing_tier: None,
        usage_is_observed: true,
        provider_reported_cost_usd: None,
        usage: batch.usage,
    })?;
    recorder.finish().await;
    if batch.vectors.len() != 1 {
        return Err("news embedding response count mismatch".into());
    }
    let vector = batch.vectors.remove(0);
    if newsly_domain::news_embedding_norm(&vector).is_none() {
        return Err("invalid news embedding vector".into());
    }
    let expected_dimensions: Option<i32> =
        sqlx::query_scalar("SELECT dimensions FROM news_lens_embedding_models WHERE model=$1")
            .bind(&model)
            .fetch_optional(&services.pool)
            .await?;
    if expected_dimensions
        .is_some_and(|expected| usize::try_from(expected).ok() != Some(vector.len()))
    {
        return Err("news embedding dimensions changed for the configured model".into());
    }
    Ok(Preparation::Ready(PreparedNewsEmbedding {
        news_item_id: id,
        model,
        input_hash: news_lens_embeddings::input_hash(&text),
        update: NewsEmbeddingUpdate::Store(vector),
    }))
}

#[derive(Debug)]
struct EmbeddingFinalizer {
    embedding: PreparedNewsEmbedding,
}
impl TaskFinalizer for EmbeddingFinalizer {
    fn apply<'a>(
        &'a self,
        tx: &'a mut Transaction<'static, Postgres>,
    ) -> HandlerFinalizerFuture<'a> {
        Box::pin(async move {
            // The worker owns the exact queue lease here; lock the source before checking its hash.
            sqlx::query("SELECT id FROM news_items WHERE id = $1::bigint FOR UPDATE")
                .bind(self.embedding.news_item_id)
                .execute(&mut **tx)
                .await?;
            let saved = news_lens_embeddings::save(tx, &self.embedding).await?;
            if saved {
                expedite_waiting_refreshes(tx, self.embedding.news_item_id).await?;
            }
            Ok(if saved {
                TaskFinalizerResult::Keep
            } else {
                TaskFinalizerResult::Override(TaskResult::defer(5))
            })
        })
    }
}

/// Wake the coalesced task already waiting on this source, preserving provider retry backoff.
/// This grants no admission or publication authority; preparation rechecks current visibility.
async fn expedite_waiting_refreshes(
    tx: &mut Transaction<'static, Postgres>,
    news_item_id: i64,
) -> Result<(), sqlx::Error> {
    let updated = sqlx::query(
        r"WITH waiting AS MATERIALIZED (
            SELECT task.id FROM processing_tasks AS task
            WHERE task.task_type = 'briefing_refresh' AND task.status = 'pending'
              AND task.retry_count = 0
              AND task.payload->>'waiting_for_news_embeddings' = 'true'
              AND task.available_at > timezone('UTC', now())
              AND EXISTS (
                  SELECT 1 FROM briefing_pending_sources AS pending
                  WHERE pending.user_id = task.owner_user_id
                    AND pending.source_kind = 'news' AND pending.source_id = $1::bigint
              )
            ORDER BY task.id FOR UPDATE OF task
          )
          UPDATE processing_tasks AS task SET available_at = timezone('UTC', now())
          FROM waiting WHERE task.id = waiting.id",
    )
    .bind(news_item_id)
    .execute(&mut **tx)
    .await?;
    if updated.rows_affected() > 0 {
        newsly_queue::notify_queue_in_transaction(
            tx,
            TaskType::BriefingRefresh.spec().queue,
            &serde_json::json!({"reason": "news_embeddings_ready"}).to_string(),
        )
        .await?;
    }
    Ok(())
}

#[derive(Debug, Default, Clone)]
pub(super) struct MissingNewsEmbeddings {
    pub model: String,
    pub keys: Vec<(i64, String)>,
}

impl MissingNewsEmbeddings {
    pub(super) fn requests(&self) -> Vec<EnqueueRequest> {
        self.keys
            .iter()
            .map(|(id, hash)| request(*id, &self.model, hash))
            .collect()
    }

    pub(super) async fn any_ready(
        &self,
        tx: &mut Transaction<'_, Postgres>,
    ) -> Result<bool, sqlx::Error> {
        let ids = self.keys.iter().map(|(id, _)| *id).collect::<Vec<_>>();
        // Serialize only with the embedding finalizer's FOR UPDATE. A fresh snapshot
        // then sees completed work, or its writer sees the sweep after we commit.
        sqlx::query(
            "SELECT id FROM news_items WHERE id=ANY($1::bigint[]) ORDER BY id FOR KEY SHARE",
        )
        .bind(ids)
        .execute(&mut **tx)
        .await?;
        let vectors = news_lens_embeddings::load_many(tx, &self.keys, &self.model).await?;
        Ok(vectors.iter().any(Option::is_some))
    }
}

#[derive(Default)]
pub(super) struct ReadyNews {
    pub sources: Vec<newsly_db::BriefingUnassignedSource>,
    pub vectors: Vec<Vec<f64>>,
    pub failed: Vec<newsly_db::BriefingUnassignedSource>,
    pub missing: MissingNewsEmbeddings,
}

/// Missing or failed news never removes ready siblings from the composition pass.
pub(super) async fn ready_news(
    pool: &sqlx::PgPool,
    pending: &[newsly_db::BriefingUnassignedSource],
    model: &str,
) -> Result<ReadyNews, sqlx::Error> {
    let mut result = ReadyNews::default();
    if pending.is_empty() {
        return Ok(result);
    }
    let keyed = pending
        .iter()
        .map(|source| {
            (
                source.source_id,
                news_lens_embeddings::input_hash(&source.source.embedding_text()),
            )
        })
        .collect::<Vec<_>>();
    let mut connection = pool.acquire().await?;
    let loaded = news_lens_embeddings::load_many(&mut connection, &keyed, model).await?;
    let mut missing = keyed
        .into_iter()
        .zip(&loaded)
        .filter(|(_, vector)| vector.is_none())
        .map(|(key, _)| key)
        .collect::<Vec<_>>();
    let failed =
        news_lens_embeddings::preparation_failed_many(&mut connection, &missing, model).await?;
    missing.retain(|(id, _)| !failed.contains(id));
    result.missing = MissingNewsEmbeddings {
        model: model.into(),
        keys: missing,
    };
    for (source, vector) in pending.iter().zip(loaded) {
        if let Some(vector) = vector {
            result.sources.push(source.clone());
            result.vectors.push(vector);
        } else if failed.contains(&source.source_id) {
            result.failed.push(source.clone());
        }
    }
    Ok(result)
}

fn request(id: i64, model: &str, hash: &str) -> EnqueueRequest {
    let mut request = EnqueueRequest::new(TaskType::PrepareNewsLens);
    request.priority = 10;
    // The worker checks all three fields against current input before calling the provider.
    request.payload = Some(serde_json::Map::from_iter([
        ("news_item_id".into(), id.into()),
        ("embedding_model".into(), model.into()),
        ("input_hash".into(), hash.into()),
        (
            "encoder_version".into(),
            news_lens_embeddings::ENCODER_VERSION.into(),
        ),
    ]));
    request.dedupe = Some(true);
    request.dedupe_key = Some(format!("news-lens:{id}"));
    request
}

#[cfg(test)]
mod tests {
    use super::*;
    use newsly_domain::{ResourceKey, RuntimeOwner};
    use newsly_queue::{ClaimRequest, ClaimRuntimeScope, QueueKernel, TaskQueue};

    #[sqlx::test]
    async fn foreground_preparation_promotes_the_existing_global_task(pool: sqlx::PgPool) {
        newsly_db::run_migrations(&pool).await.unwrap();
        let queue = QueueKernel::new(pool.clone());
        let mut first = request(1, "test", "first");
        first.priority = -10;
        let old = queue.enqueue(first).await.unwrap();
        let mut second = request(2, "test", "second");
        second.priority = -10;
        let needed = queue.enqueue(second).await.unwrap();
        assert_eq!(
            queue.enqueue(request(2, "test", "updated")).await.unwrap(),
            needed
        );
        let count: i64 = sqlx::query_scalar(
            "SELECT count(*) FROM processing_tasks WHERE task_type='prepare_news_lens'",
        )
        .fetch_one(&pool)
        .await
        .unwrap();
        assert_eq!(count, 2);
        let scope = ClaimRuntimeScope::namespaces(
            RuntimeOwner::Rust,
            [ResourceKey::new("prepare_news_lens").unwrap()],
        )
        .unwrap();
        let claim = ClaimRequest::for_queue("warm-priority-test", TaskQueue::Llm, scope);
        let next = queue.claim(&claim).await.unwrap().unwrap();
        assert_eq!(next.id, needed);
        assert_ne!(next.id, old);
    }
}

#[cfg(test)]
mod readiness_tests {
    use super::*;

    #[sqlx::test(migrations = false)]
    async fn cached_missing_and_failed_stories_are_isolated(pool: sqlx::PgPool) {
        newsly_db::run_migrations(&pool).await.unwrap();
        let mut pending = Vec::new();
        let mut connection = pool.acquire().await.unwrap();
        for key in ["cached", "missing", "failed"] {
            let id:i64=sqlx::query_scalar("INSERT INTO news_items(ingest_key,visibility_scope,platform,status,summary_text,raw_metadata,ingested_at,created_at) VALUES($1,'global','hackernews','ready','Summary','{}',timezone('UTC',now()),timezone('UTC',now())) RETURNING id::bigint").bind(key).fetch_one(&mut *connection).await.unwrap();
            let source = news_lens_embeddings::source(&mut connection, id)
                .await
                .unwrap()
                .unwrap();
            let hash = news_lens_embeddings::input_hash(&source.embedding_text());
            if key == "cached" {
                news_lens_embeddings::save(
                    &mut connection,
                    &PreparedNewsEmbedding {
                        news_item_id: id,
                        model: "test-model".into(),
                        input_hash: hash,
                        update: NewsEmbeddingUpdate::Store(vec![0.2, 0.8]),
                    },
                )
                .await
                .unwrap();
            } else if key == "failed" {
                let payload = serde_json::json!({"news_item_id":id,"embedding_model":"test-model","input_hash":hash,"encoder_version":news_lens_embeddings::ENCODER_VERSION});
                sqlx::query("INSERT INTO processing_tasks(task_type,status,queue_name,payload,completed_at,executor_runtime,executor_version,executor_namespace) VALUES('prepare_news_lens','failed','llm',$1,timezone('UTC',now()),'rust',1,'prepare_news_lens')").bind(payload).execute(&mut *connection).await.unwrap();
            }
            pending.push(newsly_db::BriefingUnassignedSource {
                pending_id: id,
                source_id: id,
                source_kind: "news".into(),
                enqueued_at: chrono::Utc::now(),
                source,
            });
        }
        drop(connection);
        let ready = ready_news(&pool, &pending, "test-model").await.unwrap();
        assert_eq!(ready.sources, vec![pending[0].clone()]);
        assert_eq!(ready.vectors, vec![vec![0.2, 0.8]]);
        assert_eq!(ready.failed, vec![pending[2].clone()]);
        let work = ready.missing.requests();
        assert_eq!(work.len(), 1);
        let task = work[0].payload.as_ref().unwrap();
        assert_eq!(task["news_item_id"], pending[1].source_id);
        assert_eq!(task["embedding_model"], "test-model");
        assert_eq!(
            task["encoder_version"],
            news_lens_embeddings::ENCODER_VERSION
        );
        assert_eq!(
            task["input_hash"],
            news_lens_embeddings::input_hash(&pending[1].source.embedding_text())
        );

        let seed = newsly_db::PreparedBriefingRefreshSeed {
            task_id: 1,
            user_id: 1,
            mode: newsly_db::BriefingRefreshMode::Append,
            starting_version: 1,
            pending_added: 0,
            prepared_state_changed: false,
            lens_assignment: newsly_db::BriefingLensAssignmentSnapshot {
                pending_sources: pending.clone(),
                active_lenses: vec![],
                active_news_lens_keys: vec!["technology".into()],
                all_lens_keys: vec!["technology".into()],
                next_news_position: 1,
            },
            claim_fence: newsly_db::BriefingRefreshClaimFence {
                locked_by: "test".into(),
                lease_token: uuid::Uuid::nil(),
                retry_count: 0,
                executor_runtime: "rust".into(),
                executor_version: 1,
                executor_namespace: "briefing_refresh".into(),
            },
        };
        let healthy = newsly_db::BriefingPendingLensAssignment {
            pending_id: pending[0].pending_id,
            source_id: pending[0].source_id,
            source_kind: "news".into(),
            lens_key: "technology".into(),
        };
        let mut plan = newsly_db::BriefingLensAssignmentPlan {
            task_id: 1,
            user_id: 1,
            starting_version: 1,
            assignments: vec![healthy.clone()],
            centroid_mutations: vec![],
            new_lenses: vec![],
            usage: vec![],
        };
        crate::briefing_refresh::semantic_lenses::assign_failed_sources(
            &mut plan,
            &seed,
            &ready.failed,
        );
        assert_eq!(plan.assignments[0], healthy);
        assert_eq!(plan.assignments[1].source_id, pending[2].source_id);
        assert_eq!(plan.assignments[1].lens_key, "misc");
        assert_eq!(plan.assignments.len(), 2); // Missing story remains pending; it is not assigned or marked read.
    }
}

#[cfg(test)]
mod wakeup_tests {
    use super::*;

    use crate::briefing_refresh::finalizer::BriefingRefreshFinalizer;
    use newsly_db::{BriefingRefreshMode, BriefingRefreshPublication, PreparedBriefingRefresh};
    use newsly_queue::{
        ClaimRequest, ClaimRuntimeScope, FencedFinalization, QueueKernel, TaskQueue,
    };

    async fn race_fixture(
        pool: &sqlx::PgPool,
    ) -> (
        EmbeddingFinalizer,
        BriefingRefreshFinalizer,
        FencedFinalization,
        i64,
    ) {
        newsly_db::run_migrations(pool).await.unwrap();
        let embedding = source(pool).await;
        let sweep = waiting_task(pool, embedding.news_item_id, "race", false, 0, "pending").await;
        let user_id:i64 = sqlx::query_scalar(
            "UPDATE processing_tasks SET dedupe_key='briefing_refresh:' || owner_user_id || ':sweep',
                payload=(payload::jsonb || '{\"mode\":\"sweep\"}'::jsonb)::json
             WHERE id=$1::bigint RETURNING owner_user_id::bigint"
        ).bind(sweep).fetch_one(pool).await.unwrap();
        let queue = QueueKernel::new(pool.clone());
        let mut request = EnqueueRequest::new(TaskType::BriefingRefresh);
        request.owner_user_id = Some(user_id);
        request.payload = serde_json::json!({"user_id":user_id,"mode":"append"})
            .as_object()
            .cloned();
        let task_id = queue.enqueue(request).await.unwrap();
        let scope = ClaimRuntimeScope::namespaces(
            newsly_domain::RuntimeOwner::Rust,
            [newsly_domain::ResourceKey::new("briefing_refresh").unwrap()],
        )
        .unwrap();
        let claim = queue
            .claim(&ClaimRequest::for_queue("race", TaskQueue::Llm, scope))
            .await
            .unwrap()
            .unwrap();
        assert_eq!(claim.id, task_id);
        let missing = MissingNewsEmbeddings {
            model: embedding.model.clone(),
            keys: vec![(embedding.news_item_id, embedding.input_hash.clone())],
        };
        let publication = BriefingRefreshPublication {
            prepared: PreparedBriefingRefresh {
                task_id,
                user_id,
                mode: BriefingRefreshMode::Append,
                starting_version: 0,
                prepared_state_changed: false,
                append_batches: vec![],
                compaction_batches: vec![],
            },
            append_segments: vec![],
            compactions: vec![],
            embedding_usage: vec![],
            finalized_at: chrono::Utc::now(),
        };
        let fence = queue
            .begin_fenced_finalization(&claim, &TaskResult::ok(), 3)
            .await
            .unwrap()
            .unwrap();
        let config = crate::briefing_refresh::BriefingRefreshWorkerConfig::from_env()
            .unwrap()
            .repository;
        let refresh = BriefingRefreshFinalizer::new(queue, publication, config, 0, true, missing);
        (EmbeddingFinalizer { embedding }, refresh, fence, sweep)
    }

    async fn wait_for_lock(pool: &sqlx::PgPool, blocked: i32) {
        tokio::time::timeout(std::time::Duration::from_secs(3), async {
            loop {
                let waiting: bool =
                    sqlx::query_scalar("SELECT cardinality(pg_blocking_pids($1)) > 0")
                        .bind(blocked)
                        .fetch_one(pool)
                        .await
                        .unwrap();
                if waiting {
                    break;
                }
                tokio::task::yield_now().await;
            }
        })
        .await
        .expect("the second finalizer must wait on the first");
    }

    #[sqlx::test(migrations = false)]
    async fn embedding_commits_first_and_the_refresh_wakes_its_coalesced_successor(
        pool: sqlx::PgPool,
    ) {
        let (embedding, refresh, mut fence, sweep) = race_fixture(&pool).await;
        let mut listener = sqlx::postgres::PgListener::connect_with(&pool)
            .await
            .unwrap();
        listener
            .listen(&TaskQueue::Llm.notify_channel())
            .await
            .unwrap();
        let mut tx = pool.begin().await.unwrap();
        embedding.apply(&mut tx).await.unwrap();
        let pid = sqlx::query_scalar("SELECT pg_backend_pid()")
            .fetch_one(&mut **fence.transaction_mut())
            .await
            .unwrap();
        let (result, ()) = tokio::join!(refresh.apply(fence.transaction_mut()), async {
            wait_for_lock(&pool, pid).await;
            tx.commit().await.unwrap();
        });
        assert!(matches!(result.unwrap(), TaskFinalizerResult::Keep));
        fence.finish().await.unwrap().unwrap();
        assert!(available(&pool, sweep).await <= chrono::Utc::now().naive_utc());
        let wake = tokio::time::timeout(std::time::Duration::from_secs(2), listener.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(wake.channel(), TaskQueue::Llm.notify_channel());
    }

    #[sqlx::test(migrations = false)]
    async fn refresh_commits_first_and_the_embedding_wakes_its_successor(pool: sqlx::PgPool) {
        let (embedding, refresh, mut fence, sweep) = race_fixture(&pool).await;
        refresh.apply(fence.transaction_mut()).await.unwrap();
        let mut tx = pool.begin().await.unwrap();
        let pid = sqlx::query_scalar("SELECT pg_backend_pid()")
            .fetch_one(&mut *tx)
            .await
            .unwrap();
        let (result, ()) = tokio::join!(embedding.apply(&mut tx), async {
            wait_for_lock(&pool, pid).await;
            fence.finish().await.unwrap().unwrap();
        });
        assert!(matches!(result.unwrap(), TaskFinalizerResult::Keep));
        assert!(available(&pool, sweep).await > chrono::Utc::now().naive_utc());
        tx.commit().await.unwrap();
        assert!(available(&pool, sweep).await <= chrono::Utc::now().naive_utc());
    }

    #[sqlx::test(migrations = false)]
    async fn concurrent_sweep_insertion_keeps_the_embedding_wake(pool: sqlx::PgPool) {
        let (embedding, refresh, mut fence, sweep) = race_fixture(&pool).await;
        // Simulate ingestion reserving the same unique key while an append is finalizing.
        let key: String =
            sqlx::query_scalar("SELECT dedupe_key FROM processing_tasks WHERE id=$1::bigint")
                .bind(sweep)
                .fetch_one(&pool)
                .await
                .unwrap();
        sqlx::query("UPDATE processing_tasks SET dedupe_key=NULL WHERE id=$1::bigint")
            .bind(sweep)
            .execute(&pool)
            .await
            .unwrap();
        let mut writer = pool.begin().await.unwrap();
        sqlx::query("UPDATE processing_tasks SET dedupe_key=$2 WHERE id=$1::bigint")
            .bind(sweep)
            .bind(key)
            .execute(&mut *writer)
            .await
            .unwrap();
        let pid = sqlx::query_scalar("SELECT pg_backend_pid()")
            .fetch_one(&mut **fence.transaction_mut())
            .await
            .unwrap();
        let (result, ()) = tokio::join!(refresh.apply(fence.transaction_mut()), async {
            wait_for_lock(&pool, pid).await;
            writer.commit().await.unwrap();
        });
        assert!(matches!(result.unwrap(), TaskFinalizerResult::Keep));
        fence.finish().await.unwrap().unwrap();
        assert!(available(&pool, sweep).await > chrono::Utc::now().naive_utc());
        let mut tx = pool.begin().await.unwrap();
        embedding.apply(&mut tx).await.unwrap();
        tx.commit().await.unwrap();
        assert!(available(&pool, sweep).await <= chrono::Utc::now().naive_utc());
    }

    async fn source(pool: &sqlx::PgPool) -> PreparedNewsEmbedding {
        let id: i64 = sqlx::query_scalar("INSERT INTO news_items(ingest_key,visibility_scope,platform,status,summary_text,raw_metadata,ingested_at,created_at) VALUES('wakeup','global','hackernews','ready','Original summary','{}',now(),now()) RETURNING id::bigint")
            .fetch_one(pool).await.unwrap();
        let mut connection = pool.acquire().await.unwrap();
        let source = news_lens_embeddings::source(&mut connection, id)
            .await
            .unwrap()
            .unwrap();
        PreparedNewsEmbedding {
            news_item_id: id,
            model: "test-model".into(),
            input_hash: news_lens_embeddings::input_hash(&source.embedding_text()),
            update: NewsEmbeddingUpdate::Store(vec![0.2, 0.8]),
        }
    }

    async fn waiting_task(
        pool: &sqlx::PgPool,
        news_id: i64,
        name: &str,
        marked: bool,
        retries: i32,
        status: &str,
    ) -> i64 {
        let user: i64 = sqlx::query_scalar("INSERT INTO users(apple_id,email,is_active,is_admin) VALUES($1,$2,true,false) RETURNING id::bigint")
            .bind(name).bind(format!("{name}@example.com")).fetch_one(pool).await.unwrap();
        sqlx::query("INSERT INTO briefing_pending_sources(user_id,source_kind,source_id) VALUES($1::bigint::integer,'news',$2::bigint::integer)")
            .bind(user).bind(news_id).execute(pool).await.unwrap();
        sqlx::query_scalar("INSERT INTO processing_tasks(task_type,status,queue_name,owner_user_id,payload,retry_count,available_at,executor_runtime,executor_version,executor_namespace) VALUES('briefing_refresh',$1,'llm',$2::bigint::integer,$3,$4,timezone('UTC',now())+interval '1 hour','rust',1,'briefing_refresh') RETURNING id::bigint")
            .bind(status).bind(user).bind(serde_json::json!({"user_id":user,"waiting_for_news_embeddings":marked})).bind(retries).fetch_one(pool).await.unwrap()
    }

    async fn available(pool: &sqlx::PgPool, task: i64) -> chrono::NaiveDateTime {
        sqlx::query_scalar("SELECT available_at FROM processing_tasks WHERE id=$1::bigint")
            .bind(task)
            .fetch_one(pool)
            .await
            .unwrap()
    }

    #[sqlx::test(migrations = false)]
    async fn successful_vectors_wake_only_relevant_waiting_tasks_without_new_fanout(
        pool: sqlx::PgPool,
    ) {
        newsly_db::run_migrations(&pool).await.unwrap();
        let embedding = source(&pool).await;
        let needed =
            waiting_task(&pool, embedding.news_item_id, "needed", true, 0, "pending").await;
        let other = waiting_task(
            &pool,
            embedding.news_item_id + 1,
            "other",
            true,
            0,
            "pending",
        )
        .await;
        let backoff =
            waiting_task(&pool, embedding.news_item_id, "backoff", true, 1, "pending").await;
        let editorial = waiting_task(
            &pool,
            embedding.news_item_id,
            "editorial",
            false,
            0,
            "pending",
        )
        .await;
        let running = waiting_task(
            &pool,
            embedding.news_item_id,
            "running",
            true,
            0,
            "processing",
        )
        .await;
        let protected = [other, backoff, editorial, running];
        let mut before = Vec::new();
        for task in protected {
            before.push(available(&pool, task).await);
        }
        let finalizer = EmbeddingFinalizer { embedding };
        let mut tx = pool.begin().await.unwrap();
        assert!(matches!(
            finalizer.apply(&mut tx).await.unwrap(),
            TaskFinalizerResult::Keep
        ));
        tx.commit().await.unwrap();
        assert!(available(&pool, needed).await <= chrono::Utc::now().naive_utc());
        for (index, task) in protected.into_iter().enumerate() {
            assert_eq!(available(&pool, task).await, before[index]);
        }
        let count: i64 = sqlx::query_scalar("SELECT count(*) FROM processing_tasks")
            .fetch_one(&pool)
            .await
            .unwrap();
        assert_eq!(count, 5);
        // Another vector completion coalesces into the same now-eligible task.
        let first = available(&pool, needed).await;
        let mut tx = pool.begin().await.unwrap();
        finalizer.apply(&mut tx).await.unwrap();
        tx.commit().await.unwrap();
        assert_eq!(available(&pool, needed).await, first);
    }

    #[sqlx::test(migrations = false)]
    async fn stale_vectors_cannot_publish_or_wake_and_rolled_back_finalization_is_atomic(
        pool: sqlx::PgPool,
    ) {
        newsly_db::run_migrations(&pool).await.unwrap();
        let embedding = source(&pool).await;
        let task = waiting_task(&pool, embedding.news_item_id, "stale", true, 0, "pending").await;
        let before = available(&pool, task).await;
        let finalizer = EmbeddingFinalizer { embedding };
        let mut tx = pool.begin().await.unwrap();
        finalizer.apply(&mut tx).await.unwrap();
        tx.rollback().await.unwrap();
        assert_eq!(available(&pool, task).await, before);
        sqlx::query("UPDATE news_items SET summary_text='Changed summary' WHERE id=$1::bigint")
            .bind(finalizer.embedding.news_item_id)
            .execute(&pool)
            .await
            .unwrap();
        let mut tx = pool.begin().await.unwrap();
        assert!(matches!(
            finalizer.apply(&mut tx).await.unwrap(),
            TaskFinalizerResult::Override(_)
        ));
        tx.commit().await.unwrap();
        assert_eq!(available(&pool, task).await, before);
        let count: i64 = sqlx::query_scalar("SELECT count(*) FROM news_lens_embeddings")
            .fetch_one(&pool)
            .await
            .unwrap();
        assert_eq!(count, 0);
    }
}
