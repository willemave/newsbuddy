use axum::http::StatusCode;
use newsly_db::{
    DailyCapCheckOutcome, DailyCapKind, record_user_activity, record_user_activity_in_tx,
    reserve_daily_cap_and_record_activity,
};
use serde_json::Value;
use sqlx::{PgPool, Postgres, Transaction};

use crate::error::ApiError;
use crate::write_support::internal_error;

/// Checks the user's UTC daily cap under a per-user transaction advisory lock
/// and records the activity row in the same transaction when allowed.
pub(crate) async fn enforce_daily_cap_in_tx(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
    kind: DailyCapKind,
    resource_id: Option<&str>,
    detail: Value,
    request_id: &str,
) -> Result<(), ApiError> {
    let outcome =
        reserve_daily_cap_and_record_activity(transaction, user_id, kind, resource_id, detail)
            .await
            .map_err(|error| internal_error(error, request_id))?;
    match outcome {
        DailyCapCheckOutcome::Allowed {
            current_count,
            daily_limit,
        } => {
            tracing::info!(
                user_id,
                event_type = kind.event_type(),
                resource_id = resource_id.unwrap_or(""),
                current_count,
                daily_limit,
                request_id,
                "user activity reserved in transaction"
            );
            Ok(())
        }
        DailyCapCheckOutcome::Exceeded {
            current_count,
            daily_limit,
        } => {
            tracing::warn!(
                user_id,
                limit_kind = kind.code_key(),
                current_count,
                daily_limit,
                request_id,
                "user daily cap reached"
            );
            Err(ApiError::new(
                StatusCode::TOO_MANY_REQUESTS,
                "daily_limit_reached",
                format!(
                    "Daily limit of {daily_limit} {} reached. Try again tomorrow.",
                    kind.label()
                ),
                request_id.to_owned(),
            ))
        }
    }
}

/// Logs structured user activity and persists the event inside an open write
/// transaction.
pub(crate) async fn record_activity_in_tx(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
    event_type: &str,
    resource_id: Option<&str>,
    detail: Value,
    request_id: &str,
) -> Result<(), ApiError> {
    record_user_activity_in_tx(transaction, user_id, event_type, resource_id, detail)
        .await
        .map_err(|error| internal_error(error, request_id))?;
    tracing::info!(
        user_id,
        event_type,
        resource_id = resource_id.unwrap_or(""),
        request_id,
        "user activity reserved in transaction"
    );
    Ok(())
}

/// Logs structured user activity and records the event on a read/non-transactional
/// endpoint without failing the user request if telemetry persistence fails.
pub(crate) async fn record_activity_best_effort(
    pool: &PgPool,
    user_id: i64,
    event_type: &str,
    resource_id: Option<&str>,
    detail: Value,
    request_id: &str,
) {
    match record_user_activity(pool, user_id, event_type, resource_id, detail).await {
        Ok(()) => {
            tracing::info!(
                user_id,
                event_type,
                resource_id = resource_id.unwrap_or(""),
                request_id,
                "user activity recorded"
            );
        }
        Err(error) => {
            tracing::warn!(
                user_id,
                event_type,
                request_id,
                error = %error,
                "failed to persist user activity event"
            );
        }
    }
}
