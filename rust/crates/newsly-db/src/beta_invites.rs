use chrono::{DateTime, Utc};
use sqlx::{FromRow, PgPool, Postgres, Transaction};
use thiserror::Error;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BetaInviteMode {
    Waitlist,
    Open,
}

impl BetaInviteMode {
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Waitlist => "waitlist",
            Self::Open => "open",
        }
    }

    #[must_use]
    pub fn parse(value: &str) -> Option<Self> {
        match value.trim().to_ascii_lowercase().as_str() {
            "waitlist" => Some(Self::Waitlist),
            "open" => Some(Self::Open),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BetaInviteStatus {
    Waitlisted,
    Admitted,
}

impl BetaInviteStatus {
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Waitlisted => "waitlisted",
            Self::Admitted => "admitted",
        }
    }

    #[must_use]
    pub fn parse(value: &str) -> Option<Self> {
        match value.trim().to_ascii_lowercase().as_str() {
            "waitlisted" => Some(Self::Waitlisted),
            "admitted" => Some(Self::Admitted),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BetaInviteConfigRecord {
    pub mode_override: Option<BetaInviteMode>,
    pub testflight_url_override: Option<String>,
    pub updated_at: DateTime<Utc>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UpdateBetaInviteConfig {
    pub mode_override: Option<BetaInviteMode>,
    pub testflight_url_override: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BetaInviteRequestRow {
    pub id: i64,
    pub email_raw: String,
    pub email_normalized: String,
    pub status: BetaInviteStatus,
    pub created_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
    pub admitted_at: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct BetaInviteCounts {
    pub total: i64,
    pub waitlisted: i64,
    pub admitted: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AdminBetaInvitesSnapshot {
    pub config: BetaInviteConfigRecord,
    pub counts: BetaInviteCounts,
    pub requests: Vec<BetaInviteRequestRow>,
}

#[derive(Debug, Error)]
pub enum BetaInviteRepositoryError {
    #[error("database error: {0}")]
    Sqlx(#[from] sqlx::Error),
    #[error("invalid beta invite mode stored in database: {0}")]
    InvalidStoredMode(String),
    #[error("invalid beta invite status stored in database: {0}")]
    InvalidStoredStatus(String),
}

#[derive(Debug, FromRow)]
struct RawConfigRow {
    mode: Option<String>,
    testflight_url: Option<String>,
    updated_at: DateTime<Utc>,
}

#[derive(Debug, FromRow)]
struct RawRequestRow {
    id: i64,
    email_raw: String,
    email_normalized: String,
    status: String,
    created_at: DateTime<Utc>,
    updated_at: DateTime<Utc>,
    admitted_at: Option<DateTime<Utc>>,
}

#[derive(Debug, FromRow)]
struct RawCountsRow {
    total: i64,
    waitlisted: i64,
    admitted: i64,
}

fn decode_config_row(
    row: RawConfigRow,
) -> Result<BetaInviteConfigRecord, BetaInviteRepositoryError> {
    let mode_override = match row.mode {
        Some(raw) => Some(
            BetaInviteMode::parse(&raw)
                .ok_or_else(|| BetaInviteRepositoryError::InvalidStoredMode(raw))?,
        ),
        None => None,
    };
    let testflight_url_override = row
        .testflight_url
        .map(|value| value.trim().to_owned())
        .filter(|value| !value.is_empty());
    Ok(BetaInviteConfigRecord {
        mode_override,
        testflight_url_override,
        updated_at: row.updated_at,
    })
}

fn decode_request_row(
    row: RawRequestRow,
) -> Result<BetaInviteRequestRow, BetaInviteRepositoryError> {
    let status = BetaInviteStatus::parse(&row.status)
        .ok_or_else(|| BetaInviteRepositoryError::InvalidStoredStatus(row.status))?;
    Ok(BetaInviteRequestRow {
        id: row.id,
        email_raw: row.email_raw,
        email_normalized: row.email_normalized,
        status,
        created_at: row.created_at,
        updated_at: row.updated_at,
        admitted_at: row.admitted_at,
    })
}

pub async fn load_beta_invite_config(
    pool: &PgPool,
) -> Result<BetaInviteConfigRecord, BetaInviteRepositoryError> {
    let row: Option<RawConfigRow> = sqlx::query_as(
        r#"
        SELECT mode, testflight_url, updated_at
        FROM beta_invite_config
        WHERE id = 1
        "#,
    )
    .fetch_optional(pool)
    .await?;

    match row {
        Some(row) => decode_config_row(row),
        None => Ok(BetaInviteConfigRecord {
            mode_override: None,
            testflight_url_override: None,
            updated_at: Utc::now(),
        }),
    }
}

pub async fn update_beta_invite_config(
    transaction: &mut Transaction<'_, Postgres>,
    update: &UpdateBetaInviteConfig,
) -> Result<BetaInviteConfigRecord, BetaInviteRepositoryError> {
    let mode_str = update.mode_override.map(BetaInviteMode::as_str);
    let url = update
        .testflight_url_override
        .as_deref()
        .map(str::trim)
        .filter(|value| !value.is_empty());

    let row: RawConfigRow = sqlx::query_as(
        r#"
        INSERT INTO beta_invite_config (id, mode, testflight_url, updated_at)
        VALUES (1, $1, $2, NOW())
        ON CONFLICT (id) DO UPDATE
        SET mode = EXCLUDED.mode,
            testflight_url = EXCLUDED.testflight_url,
            updated_at = NOW()
        RETURNING mode, testflight_url, updated_at
        "#,
    )
    .bind(mode_str)
    .bind(url)
    .fetch_one(&mut **transaction)
    .await?;

    decode_config_row(row)
}

/// Records or idempotently updates a beta invite request.
///
/// When `effective_status` is `Admitted`, a previously waitlisted email is promoted to `Admitted`
/// and receives an `admitted_at` timestamp. When `effective_status` is `Waitlisted`, an already
/// admitted row retains its `Admitted` status so repeat submissions never downgrade access state.
pub async fn record_beta_invite_request(
    pool: &PgPool,
    email_raw: &str,
    email_normalized: &str,
    effective_status: BetaInviteStatus,
    source_ip_hash: Option<&str>,
) -> Result<BetaInviteRequestRow, BetaInviteRepositoryError> {
    let admitted = matches!(effective_status, BetaInviteStatus::Admitted);
    let row: RawRequestRow = sqlx::query_as(
        r#"
        INSERT INTO beta_invite_requests (
            email_normalized,
            email_raw,
            status,
            source_ip_hash,
            created_at,
            updated_at,
            admitted_at
        )
        VALUES (
            $1,
            $2,
            $3,
            $4,
            NOW(),
            NOW(),
            CASE WHEN $5 THEN NOW() ELSE NULL END
        )
        ON CONFLICT (email_normalized) DO UPDATE
        SET status = CASE
                WHEN beta_invite_requests.status = 'admitted' OR $5 THEN 'admitted'
                ELSE 'waitlisted'
            END,
            admitted_at = CASE
                WHEN beta_invite_requests.admitted_at IS NOT NULL THEN beta_invite_requests.admitted_at
                WHEN $5 THEN NOW()
                ELSE NULL
            END,
            updated_at = NOW()
        RETURNING id, email_raw, email_normalized, status, created_at, updated_at, admitted_at
        "#,
    )
    .bind(email_normalized)
    .bind(email_raw)
    .bind(effective_status.as_str())
    .bind(source_ip_hash)
    .bind(admitted)
    .fetch_one(pool)
    .await?;

    decode_request_row(row)
}

pub async fn load_admin_beta_invites_snapshot(
    pool: &PgPool,
    status_filter: Option<BetaInviteStatus>,
    limit: i64,
) -> Result<AdminBetaInvitesSnapshot, BetaInviteRepositoryError> {
    let config = load_beta_invite_config(pool).await?;

    let counts_row: RawCountsRow = sqlx::query_as(
        r#"
        SELECT
            COUNT(*)::BIGINT AS total,
            COUNT(*) FILTER (WHERE status = 'waitlisted')::BIGINT AS waitlisted,
            COUNT(*) FILTER (WHERE status = 'admitted')::BIGINT AS admitted
        FROM beta_invite_requests
        "#,
    )
    .fetch_one(pool)
    .await?;

    let status_value = status_filter.map(BetaInviteStatus::as_str);
    let raw_rows: Vec<RawRequestRow> = sqlx::query_as(
        r#"
        SELECT id, email_raw, email_normalized, status, created_at, updated_at, admitted_at
        FROM beta_invite_requests
        WHERE ($1::TEXT IS NULL OR status = $1)
        ORDER BY created_at DESC, id DESC
        LIMIT $2
        "#,
    )
    .bind(status_value)
    .bind(limit.clamp(1, 500))
    .fetch_all(pool)
    .await?;

    let requests = raw_rows
        .into_iter()
        .map(decode_request_row)
        .collect::<Result<Vec<_>, _>>()?;

    Ok(AdminBetaInvitesSnapshot {
        config,
        counts: BetaInviteCounts {
            total: counts_row.total,
            waitlisted: counts_row.waitlisted,
            admitted: counts_row.admitted,
        },
        requests,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mode_and_status_parsing_handles_valid_and_unknown_values() {
        assert_eq!(
            BetaInviteMode::parse("waitlist"),
            Some(BetaInviteMode::Waitlist)
        );
        assert_eq!(BetaInviteMode::parse(" OPEN "), Some(BetaInviteMode::Open));
        assert_eq!(BetaInviteMode::parse("unknown"), None);
        assert_eq!(BetaInviteMode::parse(""), None);

        assert_eq!(
            BetaInviteStatus::parse("waitlisted"),
            Some(BetaInviteStatus::Waitlisted)
        );
        assert_eq!(
            BetaInviteStatus::parse("ADMITTED"),
            Some(BetaInviteStatus::Admitted)
        );
        assert_eq!(BetaInviteStatus::parse("other"), None);
    }

    #[sqlx::test(migrations = "./migrations")]
    async fn beta_invite_config_and_idempotent_requests_persist(pool: PgPool) {
        let initial = load_beta_invite_config(&pool).await.unwrap();
        assert_eq!(initial.mode_override, None);
        assert_eq!(initial.testflight_url_override, None);

        let mut tx = pool.begin().await.unwrap();
        let updated = update_beta_invite_config(
            &mut tx,
            &UpdateBetaInviteConfig {
                mode_override: Some(BetaInviteMode::Open),
                testflight_url_override: Some(
                    "https://testflight.apple.com/join/AbCd1234".to_owned(),
                ),
            },
        )
        .await
        .unwrap();
        tx.commit().await.unwrap();
        assert_eq!(updated.mode_override, Some(BetaInviteMode::Open));
        assert_eq!(
            updated.testflight_url_override.as_deref(),
            Some("https://testflight.apple.com/join/AbCd1234")
        );

        // First submission while waitlisted creates a waitlisted row.
        let first = record_beta_invite_request(
            &pool,
            "Reader@Example.com",
            "reader@example.com",
            BetaInviteStatus::Waitlisted,
            Some("hash1"),
        )
        .await
        .unwrap();
        assert_eq!(first.status, BetaInviteStatus::Waitlisted);
        assert!(first.admitted_at.is_none());

        // Repeat submission in open mode upgrades the same row to admitted.
        let promoted = record_beta_invite_request(
            &pool,
            "reader@example.com",
            "reader@example.com",
            BetaInviteStatus::Admitted,
            Some("hash1"),
        )
        .await
        .unwrap();
        assert_eq!(promoted.id, first.id);
        assert_eq!(promoted.status, BetaInviteStatus::Admitted);
        assert!(promoted.admitted_at.is_some());

        // Repeat submission later when mode flips back to waitlist never downgrades admitted.
        let preserved = record_beta_invite_request(
            &pool,
            "reader@example.com",
            "reader@example.com",
            BetaInviteStatus::Waitlisted,
            Some("hash2"),
        )
        .await
        .unwrap();
        assert_eq!(preserved.id, first.id);
        assert_eq!(preserved.status, BetaInviteStatus::Admitted);
        assert_eq!(preserved.admitted_at, promoted.admitted_at);

        // Second waitlisted email shows up cleanly in counts and filtered snapshots.
        record_beta_invite_request(
            &pool,
            "second@example.com",
            "second@example.com",
            BetaInviteStatus::Waitlisted,
            Some("hash3"),
        )
        .await
        .unwrap();

        let all = load_admin_beta_invites_snapshot(&pool, None, 100)
            .await
            .unwrap();
        assert_eq!(all.counts.total, 2);
        assert_eq!(all.counts.admitted, 1);
        assert_eq!(all.counts.waitlisted, 1);
        assert_eq!(all.requests.len(), 2);

        let waitlisted_only =
            load_admin_beta_invites_snapshot(&pool, Some(BetaInviteStatus::Waitlisted), 100)
                .await
                .unwrap();
        assert_eq!(waitlisted_only.requests.len(), 1);
        assert_eq!(
            waitlisted_only.requests[0].email_normalized,
            "second@example.com"
        );
    }
}
