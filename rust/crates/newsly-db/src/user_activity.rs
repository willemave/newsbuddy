use chrono::{DateTime, Utc};
use serde_json::Value;
use sqlx::{FromRow, PgPool, Postgres, Transaction};
use thiserror::Error;

const DAILY_CAP_LOCK_NAMESPACE: &str = "newsly_user_daily_cap";
const MAX_RESOURCE_ID_CHARS: usize = 128;
const MAX_DETAIL_JSON_BYTES: usize = 4_096;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DailyCapKind {
    LearningDecks,
    AudioEpisodes,
    ChatTurns,
    Transcriptions,
}

impl DailyCapKind {
    #[must_use]
    pub const fn event_type(self) -> &'static str {
        match self {
            Self::LearningDecks => "learning_deck_created",
            Self::AudioEpisodes => "audio_episode_created",
            Self::ChatTurns => "chat_turn",
            Self::Transcriptions => "transcription",
        }
    }

    #[must_use]
    pub const fn label(self) -> &'static str {
        match self {
            Self::LearningDecks => "Learning Decks",
            Self::AudioEpisodes => "audio episodes",
            Self::ChatTurns => "chat turns",
            Self::Transcriptions => "transcriptions",
        }
    }

    #[must_use]
    pub const fn code_key(self) -> &'static str {
        match self {
            Self::LearningDecks => "learning_decks",
            Self::AudioEpisodes => "audio_episodes",
            Self::ChatTurns => "chat_turns",
            Self::Transcriptions => "transcriptions",
        }
    }

    #[must_use]
    pub const fn default_limit(self) -> i32 {
        match self {
            Self::LearningDecks | Self::AudioEpisodes => 10,
            Self::ChatTurns => 1_000,
            Self::Transcriptions => 100,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, FromRow)]
pub struct AppRateLimitSettings {
    pub daily_learning_decks_limit: i32,
    pub daily_audio_episodes_limit: i32,
    pub daily_chat_turns_limit: i32,
    pub daily_transcriptions_limit: i32,
    pub updated_at: DateTime<Utc>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct UpdateAppRateLimitSettings {
    pub daily_learning_decks_limit: i32,
    pub daily_audio_episodes_limit: i32,
    pub daily_chat_turns_limit: i32,
    pub daily_transcriptions_limit: i32,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct UpdateUserRateLimitOverrides {
    pub daily_learning_decks_limit: Option<i32>,
    pub daily_audio_episodes_limit: Option<i32>,
    pub daily_chat_turns_limit: Option<i32>,
    pub daily_transcriptions_limit: Option<i32>,
}

impl UpdateUserRateLimitOverrides {
    #[must_use]
    pub const fn is_all_none(&self) -> bool {
        self.daily_learning_decks_limit.is_none()
            && self.daily_audio_episodes_limit.is_none()
            && self.daily_chat_turns_limit.is_none()
            && self.daily_transcriptions_limit.is_none()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DailyCapCheckOutcome {
    Allowed {
        current_count: i64,
        daily_limit: i64,
    },
    Exceeded {
        current_count: i64,
        daily_limit: i64,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, FromRow)]
pub struct AdminUserOverviewRow {
    pub user_id: i64,
    pub email: String,
    pub full_name: Option<String>,
    pub is_active: bool,
    pub is_admin: bool,
    pub has_completed_onboarding: bool,
    pub created_at: DateTime<Utc>,
    pub last_activity_at: Option<DateTime<Utc>>,
    pub today_decks: i64,
    pub today_audio_episodes: i64,
    pub today_chat_turns: i64,
    pub today_transcriptions: i64,
    pub events_7d: i64,
    pub saved_count: i64,
    pub active_sources_count: i64,
    pub override_decks_limit: Option<i32>,
    pub override_audio_episodes_limit: Option<i32>,
    pub override_chat_turns_limit: Option<i32>,
    pub override_transcriptions_limit: Option<i32>,
}

#[derive(Debug, Clone, PartialEq, FromRow)]
pub struct AdminUserActivityRow {
    pub id: i64,
    pub user_id: i64,
    pub user_email: String,
    pub user_name: Option<String>,
    pub event_type: String,
    pub resource_id: Option<String>,
    pub detail: Value,
    pub created_at: DateTime<Utc>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct AdminUsersSnapshot {
    pub settings: AppRateLimitSettings,
    pub users: Vec<AdminUserOverviewRow>,
    pub recent_activity: Vec<AdminUserActivityRow>,
}

#[derive(Debug, Error)]
pub enum UserActivityRepositoryError {
    #[error("user activity database operation failed")]
    Sqlx(#[from] sqlx::Error),
    #[error("invalid rate limit value: {0}")]
    InvalidLimit(String),
    #[error("user {0} was not found")]
    UserNotFound(i64),
}

pub async fn load_rate_limit_settings(
    pool: &PgPool,
) -> Result<AppRateLimitSettings, UserActivityRepositoryError> {
    let row = sqlx::query_as::<_, AppRateLimitSettings>(
        r#"
        SELECT
            daily_learning_decks_limit,
            daily_audio_episodes_limit,
            daily_chat_turns_limit,
            daily_transcriptions_limit,
            updated_at
        FROM app_rate_limit_settings
        WHERE id = 1
        "#,
    )
    .fetch_optional(pool)
    .await?;
    Ok(row.unwrap_or_else(|| AppRateLimitSettings {
        daily_learning_decks_limit: DailyCapKind::LearningDecks.default_limit(),
        daily_audio_episodes_limit: DailyCapKind::AudioEpisodes.default_limit(),
        daily_chat_turns_limit: DailyCapKind::ChatTurns.default_limit(),
        daily_transcriptions_limit: DailyCapKind::Transcriptions.default_limit(),
        updated_at: Utc::now(),
    }))
}

pub async fn update_rate_limit_settings(
    transaction: &mut Transaction<'_, Postgres>,
    input: UpdateAppRateLimitSettings,
) -> Result<AppRateLimitSettings, UserActivityRepositoryError> {
    validate_non_negative(
        "daily_learning_decks_limit",
        input.daily_learning_decks_limit,
    )?;
    validate_non_negative(
        "daily_audio_episodes_limit",
        input.daily_audio_episodes_limit,
    )?;
    validate_non_negative("daily_chat_turns_limit", input.daily_chat_turns_limit)?;
    validate_non_negative(
        "daily_transcriptions_limit",
        input.daily_transcriptions_limit,
    )?;

    let row = sqlx::query_as::<_, AppRateLimitSettings>(
        r#"
        INSERT INTO app_rate_limit_settings (
            id,
            daily_learning_decks_limit,
            daily_audio_episodes_limit,
            daily_chat_turns_limit,
            daily_transcriptions_limit,
            updated_at
        )
        VALUES (1, $1, $2, $3, $4, NOW())
        ON CONFLICT (id) DO UPDATE SET
            daily_learning_decks_limit = EXCLUDED.daily_learning_decks_limit,
            daily_audio_episodes_limit = EXCLUDED.daily_audio_episodes_limit,
            daily_chat_turns_limit = EXCLUDED.daily_chat_turns_limit,
            daily_transcriptions_limit = EXCLUDED.daily_transcriptions_limit,
            updated_at = NOW()
        RETURNING
            daily_learning_decks_limit,
            daily_audio_episodes_limit,
            daily_chat_turns_limit,
            daily_transcriptions_limit,
            updated_at
        "#,
    )
    .bind(input.daily_learning_decks_limit)
    .bind(input.daily_audio_episodes_limit)
    .bind(input.daily_chat_turns_limit)
    .bind(input.daily_transcriptions_limit)
    .fetch_one(&mut **transaction)
    .await?;
    Ok(row)
}

pub async fn upsert_user_rate_limit_overrides(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
    input: UpdateUserRateLimitOverrides,
) -> Result<(), UserActivityRepositoryError> {
    if let Some(value) = input.daily_learning_decks_limit {
        validate_non_negative("daily_learning_decks_limit", value)?;
    }
    if let Some(value) = input.daily_audio_episodes_limit {
        validate_non_negative("daily_audio_episodes_limit", value)?;
    }
    if let Some(value) = input.daily_chat_turns_limit {
        validate_non_negative("daily_chat_turns_limit", value)?;
    }
    if let Some(value) = input.daily_transcriptions_limit {
        validate_non_negative("daily_transcriptions_limit", value)?;
    }

    let exists =
        sqlx::query_scalar::<_, bool>("SELECT EXISTS(SELECT 1 FROM users WHERE id = $1::bigint)")
            .bind(user_id)
            .fetch_one(&mut **transaction)
            .await?;
    if !exists {
        return Err(UserActivityRepositoryError::UserNotFound(user_id));
    }

    if input.is_all_none() {
        sqlx::query("DELETE FROM user_rate_limit_overrides WHERE user_id = $1::bigint")
            .bind(user_id)
            .execute(&mut **transaction)
            .await?;
        return Ok(());
    }

    sqlx::query(
        r#"
        INSERT INTO user_rate_limit_overrides (
            user_id,
            daily_learning_decks_limit,
            daily_audio_episodes_limit,
            daily_chat_turns_limit,
            daily_transcriptions_limit,
            updated_at
        )
        VALUES ($1::bigint, $2, $3, $4, $5, NOW())
        ON CONFLICT (user_id) DO UPDATE SET
            daily_learning_decks_limit = EXCLUDED.daily_learning_decks_limit,
            daily_audio_episodes_limit = EXCLUDED.daily_audio_episodes_limit,
            daily_chat_turns_limit = EXCLUDED.daily_chat_turns_limit,
            daily_transcriptions_limit = EXCLUDED.daily_transcriptions_limit,
            updated_at = NOW()
        "#,
    )
    .bind(user_id)
    .bind(input.daily_learning_decks_limit)
    .bind(input.daily_audio_episodes_limit)
    .bind(input.daily_chat_turns_limit)
    .bind(input.daily_transcriptions_limit)
    .execute(&mut **transaction)
    .await?;
    Ok(())
}

/// Checks the user's effective UTC-day cap under a per-user transaction advisory
/// lock and, if within budget, inserts the corresponding `user_activity_events`
/// row in the same transaction so rollbacks never consume quota.
pub async fn reserve_daily_cap_and_record_activity(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
    kind: DailyCapKind,
    resource_id: Option<&str>,
    detail: Value,
) -> Result<DailyCapCheckOutcome, UserActivityRepositoryError> {
    sqlx::query("SELECT pg_advisory_xact_lock(hashtext($1), $2::integer)")
        .bind(DAILY_CAP_LOCK_NAMESPACE)
        .bind(i32::try_from(user_id).unwrap_or(i32::MAX))
        .execute(&mut **transaction)
        .await?;

    let effective_limit = effective_daily_limit(transaction, user_id, kind).await?;
    let current_count = sqlx::query_scalar::<_, i64>(
        r#"
        SELECT COUNT(*)::bigint
        FROM user_activity_events
        WHERE user_id = $1::bigint
          AND event_type = $2
          AND created_at >= date_trunc('day', NOW() AT TIME ZONE 'UTC') AT TIME ZONE 'UTC'
        "#,
    )
    .bind(user_id)
    .bind(kind.event_type())
    .fetch_one(&mut **transaction)
    .await?;

    if current_count >= effective_limit {
        return Ok(DailyCapCheckOutcome::Exceeded {
            current_count,
            daily_limit: effective_limit,
        });
    }

    insert_user_activity_event(
        &mut **transaction,
        user_id,
        kind.event_type(),
        resource_id,
        detail,
    )
    .await?;

    Ok(DailyCapCheckOutcome::Allowed {
        current_count: current_count + 1,
        daily_limit: effective_limit,
    })
}

pub async fn record_user_activity_in_tx(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
    event_type: &str,
    resource_id: Option<&str>,
    detail: Value,
) -> Result<(), UserActivityRepositoryError> {
    insert_user_activity_event(&mut **transaction, user_id, event_type, resource_id, detail).await
}

pub async fn record_user_activity(
    pool: &PgPool,
    user_id: i64,
    event_type: &str,
    resource_id: Option<&str>,
    detail: Value,
) -> Result<(), UserActivityRepositoryError> {
    insert_user_activity_event(pool, user_id, event_type, resource_id, detail).await
}

pub async fn load_admin_users_snapshot(
    pool: &PgPool,
    user_filter: Option<i64>,
    event_filter: Option<&str>,
    activity_limit: i64,
) -> Result<AdminUsersSnapshot, UserActivityRepositoryError> {
    let settings = load_rate_limit_settings(pool).await?;
    let bounded_limit = activity_limit.clamp(1, 500);

    let users = sqlx::query_as::<_, AdminUserOverviewRow>(
        r#"
        WITH utc_today AS (
            SELECT (date_trunc('day', NOW() AT TIME ZONE 'UTC') AT TIME ZONE 'UTC') AS start_at
        ),
        activity_agg AS (
            SELECT
                user_id,
                MAX(created_at) AS last_activity_at,
                COUNT(*) FILTER (
                    WHERE event_type = 'learning_deck_created'
                      AND created_at >= (SELECT start_at FROM utc_today)
                )::bigint AS today_decks,
                COUNT(*) FILTER (
                    WHERE event_type = 'audio_episode_created'
                      AND created_at >= (SELECT start_at FROM utc_today)
                )::bigint AS today_audio_episodes,
                COUNT(*) FILTER (
                    WHERE event_type = 'chat_turn'
                      AND created_at >= (SELECT start_at FROM utc_today)
                )::bigint AS today_chat_turns,
                COUNT(*) FILTER (
                    WHERE event_type = 'transcription'
                      AND created_at >= (SELECT start_at FROM utc_today)
                )::bigint AS today_transcriptions,
                COUNT(*) FILTER (
                    WHERE created_at >= NOW() - INTERVAL '7 days'
                )::bigint AS events_7d
            FROM user_activity_events
            GROUP BY user_id
        ),
        saves_agg AS (
            SELECT user_id, COUNT(*)::bigint AS saved_count
            FROM content_knowledge_saves
            GROUP BY user_id
        ),
        sources_agg AS (
            SELECT user_id, COUNT(*)::bigint AS active_sources_count
            FROM user_scraper_configs
            WHERE is_active = TRUE
            GROUP BY user_id
        )
        SELECT
            u.id::bigint AS user_id,
            u.email,
            u.full_name,
            u.is_active,
            u.is_admin,
            u.has_completed_onboarding,
            u.created_at,
            a.last_activity_at,
            COALESCE(a.today_decks, 0)::bigint AS today_decks,
            COALESCE(a.today_audio_episodes, 0)::bigint AS today_audio_episodes,
            COALESCE(a.today_chat_turns, 0)::bigint AS today_chat_turns,
            COALESCE(a.today_transcriptions, 0)::bigint AS today_transcriptions,
            COALESCE(a.events_7d, 0)::bigint AS events_7d,
            COALESCE(s.saved_count, 0)::bigint AS saved_count,
            COALESCE(src.active_sources_count, 0)::bigint AS active_sources_count,
            o.daily_learning_decks_limit AS override_decks_limit,
            o.daily_audio_episodes_limit AS override_audio_episodes_limit,
            o.daily_chat_turns_limit AS override_chat_turns_limit,
            o.daily_transcriptions_limit AS override_transcriptions_limit
        FROM users AS u
        LEFT JOIN activity_agg AS a ON a.user_id = u.id
        LEFT JOIN saves_agg AS s ON s.user_id = u.id
        LEFT JOIN sources_agg AS src ON src.user_id = u.id
        LEFT JOIN user_rate_limit_overrides AS o ON o.user_id = u.id
        WHERE ($1::bigint IS NULL OR u.id = $1::bigint)
        ORDER BY COALESCE(a.last_activity_at, u.created_at) DESC, u.id DESC
        LIMIT 250
        "#,
    )
    .bind(user_filter)
    .fetch_all(pool)
    .await?;

    let recent_activity = sqlx::query_as::<_, AdminUserActivityRow>(
        r#"
        SELECT
            e.id::bigint AS id,
            e.user_id::bigint AS user_id,
            u.email AS user_email,
            u.full_name AS user_name,
            e.event_type,
            e.resource_id,
            e.detail,
            e.created_at
        FROM user_activity_events AS e
        JOIN users AS u ON u.id = e.user_id
        WHERE ($1::bigint IS NULL OR e.user_id = $1::bigint)
          AND ($2::text IS NULL OR e.event_type = $2::text)
        ORDER BY e.created_at DESC, e.id DESC
        LIMIT $3::bigint
        "#,
    )
    .bind(user_filter)
    .bind(event_filter)
    .bind(bounded_limit)
    .fetch_all(pool)
    .await?;

    Ok(AdminUsersSnapshot {
        settings,
        users,
        recent_activity,
    })
}

async fn effective_daily_limit(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
    kind: DailyCapKind,
) -> Result<i64, UserActivityRepositoryError> {
    let row = sqlx::query_as::<
        _,
        (
            Option<i32>,
            Option<i32>,
            Option<i32>,
            Option<i32>,
            i32,
            i32,
            i32,
            i32,
        ),
    >(
        r#"
        SELECT
            o.daily_learning_decks_limit,
            o.daily_audio_episodes_limit,
            o.daily_chat_turns_limit,
            o.daily_transcriptions_limit,
            COALESCE(g.daily_learning_decks_limit, $2),
            COALESCE(g.daily_audio_episodes_limit, $3),
            COALESCE(g.daily_chat_turns_limit, $4),
            COALESCE(g.daily_transcriptions_limit, $5)
        FROM (SELECT 1 AS id) AS anchor
        LEFT JOIN app_rate_limit_settings AS g ON g.id = anchor.id
        LEFT JOIN user_rate_limit_overrides AS o ON o.user_id = $1::bigint
        "#,
    )
    .bind(user_id)
    .bind(DailyCapKind::LearningDecks.default_limit())
    .bind(DailyCapKind::AudioEpisodes.default_limit())
    .bind(DailyCapKind::ChatTurns.default_limit())
    .bind(DailyCapKind::Transcriptions.default_limit())
    .fetch_one(&mut **transaction)
    .await?;

    let limit = match kind {
        DailyCapKind::LearningDecks => row.0.unwrap_or(row.4),
        DailyCapKind::AudioEpisodes => row.1.unwrap_or(row.5),
        DailyCapKind::ChatTurns => row.2.unwrap_or(row.6),
        DailyCapKind::Transcriptions => row.3.unwrap_or(row.7),
    };
    Ok(i64::from(limit.max(0)))
}

async fn insert_user_activity_event<'e, E>(
    executor: E,
    user_id: i64,
    event_type: &str,
    resource_id: Option<&str>,
    detail: Value,
) -> Result<(), UserActivityRepositoryError>
where
    E: sqlx::Executor<'e, Database = Postgres>,
{
    let bounded_resource = resource_id
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(|value| {
            value
                .chars()
                .take(MAX_RESOURCE_ID_CHARS)
                .collect::<String>()
        });
    let bounded_detail = bound_detail_json(detail);

    sqlx::query(
        r#"
        INSERT INTO user_activity_events (user_id, event_type, resource_id, detail)
        VALUES ($1::bigint, $2, $3, $4)
        "#,
    )
    .bind(user_id)
    .bind(event_type)
    .bind(bounded_resource)
    .bind(bounded_detail)
    .execute(executor)
    .await?;
    Ok(())
}

fn bound_detail_json(detail: Value) -> Value {
    let serialized = serde_json::to_string(&detail).unwrap_or_else(|_| "{}".to_owned());
    if serialized.len() <= MAX_DETAIL_JSON_BYTES {
        return detail;
    }
    serde_json::json!({ "truncated": true })
}

fn validate_non_negative(name: &str, value: i32) -> Result<(), UserActivityRepositoryError> {
    if value < 0 {
        return Err(UserActivityRepositoryError::InvalidLimit(format!(
            "{name} must be >= 0"
        )));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    async fn insert_test_user(pool: &PgPool, suffix: &str) -> i64 {
        sqlx::query_scalar::<_, i64>(
            r#"
            INSERT INTO users (
                apple_id, email, full_name, is_admin, is_active,
                has_completed_new_user_tutorial, has_completed_onboarding,
                reading_experience, created_at, updated_at
            )
            VALUES ($1, $2, 'Tester', FALSE, TRUE, FALSE, TRUE, 'stories', NOW(), NOW())
            RETURNING id::bigint
            "#,
        )
        .bind(format!("apple-test-{suffix}"))
        .bind(format!("tester-{suffix}@example.com"))
        .fetch_one(pool)
        .await
        .expect("insert test user")
    }

    #[sqlx::test(migrations = "./migrations")]
    async fn enforces_global_caps_and_per_user_overrides(pool: PgPool) {
        let user_id = insert_test_user(&pool, "caps").await;
        let settings = load_rate_limit_settings(&pool).await.unwrap();
        assert_eq!(settings.daily_learning_decks_limit, 10);
        assert_eq!(settings.daily_audio_episodes_limit, 10);
        assert_eq!(settings.daily_chat_turns_limit, 1_000);
        assert_eq!(settings.daily_transcriptions_limit, 100);

        // Lower global deck limit to 2 and verify enforcement.
        let mut tx = pool.begin().await.unwrap();
        update_rate_limit_settings(
            &mut tx,
            UpdateAppRateLimitSettings {
                daily_learning_decks_limit: 2,
                daily_audio_episodes_limit: 10,
                daily_chat_turns_limit: 1_000,
                daily_transcriptions_limit: 100,
            },
        )
        .await
        .unwrap();
        tx.commit().await.unwrap();

        for expected in 1..=2 {
            let mut tx = pool.begin().await.unwrap();
            let outcome = reserve_daily_cap_and_record_activity(
                &mut tx,
                user_id,
                DailyCapKind::LearningDecks,
                Some(&expected.to_string()),
                json!({}),
            )
            .await
            .unwrap();
            assert_eq!(
                outcome,
                DailyCapCheckOutcome::Allowed {
                    current_count: expected,
                    daily_limit: 2,
                }
            );
            tx.commit().await.unwrap();
        }

        // 3rd attempt must be rejected.
        let mut tx = pool.begin().await.unwrap();
        let blocked = reserve_daily_cap_and_record_activity(
            &mut tx,
            user_id,
            DailyCapKind::LearningDecks,
            Some("3"),
            json!({}),
        )
        .await
        .unwrap();
        assert_eq!(
            blocked,
            DailyCapCheckOutcome::Exceeded {
                current_count: 2,
                daily_limit: 2,
            }
        );
        tx.commit().await.unwrap();

        // Raise per-user override to 3 and verify 3rd attempt succeeds.
        let mut tx = pool.begin().await.unwrap();
        upsert_user_rate_limit_overrides(
            &mut tx,
            user_id,
            UpdateUserRateLimitOverrides {
                daily_learning_decks_limit: Some(3),
                ..Default::default()
            },
        )
        .await
        .unwrap();
        tx.commit().await.unwrap();

        let mut tx = pool.begin().await.unwrap();
        let allowed = reserve_daily_cap_and_record_activity(
            &mut tx,
            user_id,
            DailyCapKind::LearningDecks,
            Some("3"),
            json!({}),
        )
        .await
        .unwrap();
        assert_eq!(
            allowed,
            DailyCapCheckOutcome::Allowed {
                current_count: 3,
                daily_limit: 3,
            }
        );
        tx.commit().await.unwrap();

        let other_user_id = insert_test_user(&pool, "other").await;
        let filtered = load_admin_users_snapshot(&pool, Some(user_id), None, 50)
            .await
            .unwrap();
        assert_eq!(filtered.users.len(), 1);
        assert_eq!(filtered.users[0].user_id, user_id);
        assert_eq!(filtered.users[0].today_decks, 3);
        assert_eq!(filtered.users[0].override_decks_limit, Some(3));
        assert_eq!(filtered.recent_activity.len(), 3);

        let unfiltered = load_admin_users_snapshot(&pool, None, None, 50)
            .await
            .unwrap();
        assert_eq!(unfiltered.users.len(), 2);
        assert!(
            unfiltered
                .users
                .iter()
                .any(|row| row.user_id == other_user_id)
        );
    }
}
