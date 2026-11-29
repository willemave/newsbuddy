use crate::{
    AppState,
    auth::AuthenticatedUser,
    error::ApiError,
    gateway::RouteOwnershipStamp,
    request_id_from_headers,
    write_support::{decode_json, internal_error},
};
use axum::{
    Json, Router,
    extract::{State, rejection::JsonRejection},
    http::{HeaderMap, StatusCode},
    routing::get,
};
use newsly_contracts::{NewsFilterPreference, UpdateNewsFilterRequest};
use newsly_db::news_filter_preferences::{
    self as repository, NewsFilterPreferenceError, NewsFilterPreferenceRecord,
};
use newsly_queue::{EnqueueRequest, QueueKernel, TaskType};
use serde_json::json;

pub(super) fn router() -> Router<AppState> {
    Router::new().route("/api/briefing/filter", get(load).put(save))
}

#[utoipa::path(get, path = "/api/briefing/filter", operation_id = "getNewsFilter", tag = "briefing", security(("HTTPBearer" = [])), responses((status = 200, description = "Current News filter", body = NewsFilterPreference), (status = 401, description = "Invalid credentials", body = newsly_contracts::ErrorEnvelope), (status = 500, description = "Internal error", body = newsly_contracts::ErrorEnvelope)))]
pub(super) async fn load(
    State(state): State<AppState>,
    headers: HeaderMap,
    user: AuthenticatedUser,
) -> Result<Json<NewsFilterPreference>, ApiError> {
    let request_id = request_id_from_headers(&headers);
    let mut connection = state
        .database
        .pool()
        .acquire()
        .await
        .map_err(|error| internal_error(error, &request_id))?;
    let current = repository::load_current(&mut connection, user.id)
        .await
        .map_err(|error| internal_error(error, &request_id))?;
    Ok(Json(present(current)))
}

#[utoipa::path(put, path = "/api/briefing/filter", operation_id = "updateNewsFilter", tag = "briefing", request_body = UpdateNewsFilterRequest, security(("HTTPBearer" = [])), responses((status = 200, description = "Saved News filter", body = NewsFilterPreference), (status = 401, description = "Invalid credentials", body = newsly_contracts::ErrorEnvelope), (status = 409, description = "Revision conflict", body = newsly_contracts::ErrorEnvelope), (status = 422, description = "Validation error", body = newsly_contracts::ErrorEnvelope), (status = 500, description = "Internal error", body = newsly_contracts::ErrorEnvelope)))]
pub(super) async fn save(
    State(state): State<AppState>,
    headers: HeaderMap,
    user: AuthenticatedUser,
    stamp: RouteOwnershipStamp,
    payload: Result<Json<UpdateNewsFilterRequest>, JsonRejection>,
) -> Result<Json<NewsFilterPreference>, ApiError> {
    let request_id = request_id_from_headers(&headers);
    let Json(payload) = decode_json(payload, &request_id)?;
    if payload.expected_revision < 0 {
        return Err(ApiError::validation(
            "expected_revision must be nonnegative",
            &request_id,
        ));
    }
    let mut transaction =
        crate::write_support::begin_fenced(state.database.pool(), &stamp, &request_id).await?;
    let saved = repository::save(
        &mut transaction,
        user.id,
        payload.expected_revision,
        &payload.text,
        payload.enabled,
    )
    .await
    .map_err(|error| match error {
        NewsFilterPreferenceError::Conflict => ApiError::new(
            StatusCode::CONFLICT,
            "news_filter_revision_conflict",
            "News filter changed; reload before saving",
            &request_id,
        ),
        NewsFilterPreferenceError::TextTooLong | NewsFilterPreferenceError::ActivationTooLong => {
            ApiError::validation(error.to_string(), &request_id)
        }
        other => internal_error(other, &request_id),
    })?;
    let available_at = chrono::Utc::now();
    enqueue_refresh_wake(
        state.database.pool(),
        &mut transaction,
        user.id,
        available_at,
    )
    .await
    .map_err(|error| internal_error(error, &request_id))?;
    crate::write_support::commit(transaction, &request_id).await?;
    Ok(Json(present(saved)))
}

async fn enqueue_refresh_wake(
    pool: &sqlx::PgPool,
    transaction: &mut sqlx::Transaction<'_, sqlx::Postgres>,
    user_id: i64,
    available_at: chrono::DateTime<chrono::Utc>,
) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
    // A running append may have already prepared its filter snapshot. Preserve this wake as a
    // pending sweep instead of deduplicating into the processing row.
    let append_running = newsly_db::has_processing_briefing_append(transaction, user_id).await?;
    let mode = if append_running { "sweep" } else { "append" };
    let mut request = EnqueueRequest::new(TaskType::BriefingRefresh);
    request.payload = json!({"user_id": user_id, "mode": mode})
        .as_object()
        .cloned();
    request.owner_user_id = Some(user_id);
    request.dedupe_key = Some(format!("briefing_refresh:{user_id}:{mode}"));
    request.available_at = Some(available_at);
    let batch = QueueKernel::new(pool.clone())
        .enqueue_many_in_transaction(transaction, vec![request])
        .await?;
    if let Some(task_id) = batch
        .task_ids
        .first()
        .filter(|id| !batch.inserted_task_ids.contains(id))
    {
        let expedited =
            newsly_db::expedite_pending_briefing_refresh(transaction, *task_id, available_at)
                .await?;
        if expedited {
            newsly_queue::notify_queue_in_transaction(
                transaction,
                TaskType::BriefingRefresh.spec().queue,
                "briefing_refresh_expedited",
            )
            .await?;
        }
    }
    Ok(())
}

fn present(record: NewsFilterPreferenceRecord) -> NewsFilterPreference {
    NewsFilterPreference {
        revision: record.revision,
        text: record.text,
        enabled: record.enabled,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[sqlx::test(migrations = false)]
    async fn save_wake_enqueues_separate_pending_sweep_when_append_is_processing(
        pool: sqlx::PgPool,
    ) {
        newsly_db::run_migrations(&pool).await.unwrap();
        let user_id: i64 = sqlx::query_scalar(
            "INSERT INTO users(apple_id,email,is_active,is_admin) VALUES('filter-wake','filter-wake@example.test',true,false) RETURNING id::bigint",
        )
        .fetch_one(&pool)
        .await
        .unwrap();
        let append_key = format!("briefing_refresh:{user_id}:append");
        sqlx::query(
            "INSERT INTO processing_tasks(task_type,payload,status,queue_name,owner_user_id,dedupe_key,started_at,locked_at,locked_by,lease_token,lease_expires_at,executor_runtime,executor_version,executor_namespace) VALUES('briefing_refresh','{}'::json,'processing','llm',$1::bigint::integer,$2,timezone('UTC',now()),timezone('UTC',now()),'worker',$3,timezone('UTC',now())+interval '5 minutes','rust',1,'briefing_refresh')",
        )
        .bind(user_id)
        .bind(&append_key)
        .bind(uuid::Uuid::new_v4())
        .execute(&pool)
        .await
        .unwrap();

        let mut tx = pool.begin().await.unwrap();
        repository::save(&mut tx, user_id, 0, "Science", true)
            .await
            .unwrap();
        enqueue_refresh_wake(&pool, &mut tx, user_id, chrono::Utc::now())
            .await
            .unwrap();
        tx.commit().await.unwrap();

        let tasks: Vec<(String, String, Option<String>)> = sqlx::query_as(
            "SELECT status, dedupe_key, payload->>'mode' FROM processing_tasks WHERE owner_user_id = $1::bigint AND task_type = 'briefing_refresh' ORDER BY id",
        )
        .bind(user_id)
        .fetch_all(&pool)
        .await
        .unwrap();
        assert_eq!(
            tasks,
            vec![
                ("processing".to_owned(), append_key, None),
                (
                    "pending".to_owned(),
                    format!("briefing_refresh:{user_id}:sweep"),
                    Some("sweep".to_owned()),
                ),
            ]
        );
    }

    #[sqlx::test(migrations = false)]
    async fn save_wake_preserves_retry_backoff_on_existing_pending_append(pool: sqlx::PgPool) {
        newsly_db::run_migrations(&pool).await.unwrap();
        let user_id: i64 = sqlx::query_scalar(
            "INSERT INTO users(apple_id,email,is_active,is_admin) VALUES('filter-backoff','filter-backoff@example.test',true,false) RETURNING id::bigint",
        )
        .fetch_one(&pool)
        .await
        .unwrap();
        let append_key = format!("briefing_refresh:{user_id}:append");
        let available_at = chrono::DateTime::from_timestamp(1_800_000_000, 0).unwrap();
        let backoff_at = available_at + chrono::Duration::minutes(10);
        sqlx::query(
            "INSERT INTO processing_tasks(task_type,payload,status,queue_name,owner_user_id,dedupe_key,retry_count,available_at,executor_runtime,executor_version,executor_namespace) VALUES('briefing_refresh','{}'::json,'pending','llm',$1::bigint::integer,$2,1,$3,'rust',1,'briefing_refresh')",
        )
        .bind(user_id)
        .bind(&append_key)
        .bind(backoff_at.naive_utc())
        .execute(&pool)
        .await
        .unwrap();

        let mut tx = pool.begin().await.unwrap();
        repository::save(&mut tx, user_id, 0, "Science", true)
            .await
            .unwrap();
        enqueue_refresh_wake(&pool, &mut tx, user_id, available_at)
            .await
            .unwrap();
        tx.commit().await.unwrap();

        let available_at: chrono::NaiveDateTime =
            sqlx::query_scalar("SELECT available_at FROM processing_tasks WHERE dedupe_key = $1")
                .bind(&append_key)
                .fetch_one(&pool)
                .await
                .unwrap();
        assert_eq!(available_at, backoff_at.naive_utc());
    }
}
