use chrono::Utc;
use serde_json::{Value, json};
use sqlx::PgPool;

use super::{FeedBackfillEntry, FeedBackfillOrigin, persist_feed_backfill};

async fn insert_user(pool: &PgPool) -> i64 {
    sqlx::query_scalar::<_, i64>(
        r#"
        INSERT INTO users (apple_id, email, is_admin, is_active)
        VALUES ('feed-backfill-test', 'feed-backfill@example.com', false, true)
        RETURNING id::bigint
        "#,
    )
    .fetch_one(pool)
    .await
    .expect("test user should insert")
}

fn podcast_entry() -> FeedBackfillEntry {
    FeedBackfillEntry {
        url: "https://example.com/episodes/1".to_owned(),
        source_url: "https://example.com/episodes/1".to_owned(),
        title: Some("Episode one".to_owned()),
        source: Some("Configured show name".to_owned()),
        platform: "podcast".to_owned(),
        metadata: json!({
            "feed_config_id": 42,
            "feed_url": "https://example.com/feed.xml",
            "audio_url": "https://cdn.example.com/episodes/1.mp3",
            "duration_seconds": 1234,
        }),
        published_at: Some(Utc::now()),
        content_type: "podcast".to_owned(),
    }
}

#[sqlx::test]
async fn feed_backfill_preserves_normalized_metadata_and_existing_membership(pool: PgPool) {
    let user_id = insert_user(&pool).await;
    let entry = podcast_entry();
    let mut transaction = pool.begin().await.expect("transaction should begin");
    let inserted = persist_feed_backfill(
        &mut transaction,
        user_id,
        FeedBackfillOrigin::DownloadMore,
        std::slice::from_ref(&entry),
    )
    .await
    .expect("backfill should persist");
    transaction
        .commit()
        .await
        .expect("transaction should commit");

    assert_eq!(inserted.saved, 1);
    let content_id = inserted.content_ids[0];
    let (source, platform, metadata) =
        sqlx::query_as::<_, (Option<String>, Option<String>, Value)>(
            "SELECT source, platform, content_metadata::jsonb FROM contents WHERE id = $1::bigint",
        )
        .bind(content_id)
        .fetch_one(&pool)
        .await
        .expect("content should exist");
    assert_eq!(source.as_deref(), Some("Configured show name"));
    assert_eq!(platform.as_deref(), Some("podcast"));
    assert_eq!(
        metadata.get("audio_url").and_then(Value::as_str),
        Some("https://cdn.example.com/episodes/1.mp3")
    );
    assert_eq!(
        metadata.get("submitted_via").and_then(Value::as_str),
        Some("download_more")
    );

    sqlx::query(
        "UPDATE content_status SET status = 'archived' WHERE user_id = $1::bigint AND content_id = $2::bigint",
    )
    .bind(user_id)
    .bind(content_id)
    .execute(&pool)
    .await
    .expect("membership should update");

    let mut transaction = pool.begin().await.expect("transaction should begin");
    let duplicate = persist_feed_backfill(
        &mut transaction,
        user_id,
        FeedBackfillOrigin::Background,
        &[entry],
    )
    .await
    .expect("duplicate backfill should succeed");
    transaction
        .commit()
        .await
        .expect("transaction should commit");
    assert_eq!(duplicate.duplicates, 1);
    let status = sqlx::query_scalar::<_, String>(
        "SELECT status FROM content_status WHERE user_id = $1::bigint AND content_id = $2::bigint",
    )
    .bind(user_id)
    .bind(content_id)
    .fetch_one(&pool)
    .await
    .expect("membership should exist");
    assert_eq!(status, "archived");
}

#[sqlx::test]
async fn scheduled_membership_matches_only_requested_exact_urls_for_this_user_and_type(
    pool: PgPool,
) {
    use std::collections::BTreeSet;
    let user = insert_user(&pool).await;
    let other: i64 = sqlx::query_scalar(
        "INSERT INTO users (apple_id, email, is_admin, is_active)
         VALUES ('other', 'other@example.com', false, true) RETURNING id::bigint",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    sqlx::query(
        "WITH inserted AS (
           INSERT INTO contents (content_type, url, status, content_metadata, is_aggregate)
           VALUES ('article', 'https://example.com/old', 'completed', '{}', false),
                  ('article', 'https://example.com/other', 'completed', '{}', false),
                  ('article', 'https://example.com/Archive', 'completed', '{}', false),
                  ('podcast', 'https://example.com/audio', 'completed', '{}', false)
           RETURNING id, url
         )
         INSERT INTO content_status (user_id, content_id, status, created_at, updated_at)
         SELECT CASE WHEN url='https://example.com/other' THEN $2::bigint ELSE $1::bigint END,
                id, 'archived', now(), now()
         FROM inserted",
    )
    .bind(user)
    .bind(other)
    .execute(&pool)
    .await
    .unwrap();
    let candidates = [
        "https://example.com/other",
        "https://example.com/archive",
        "https://example.com/audio",
        "https://example.com/old",
        "https://example.com/old",
    ];
    let scheduled = super::known_feed_urls(&pool, user, "article", Some(&candidates))
        .await
        .unwrap();
    assert_eq!(
        scheduled,
        BTreeSet::from(["https://example.com/old".to_owned()])
    );
    let full = super::known_feed_urls(&pool, user, "article", None)
        .await
        .unwrap();
    assert_eq!(
        full,
        BTreeSet::from([
            "https://example.com/old".to_owned(),
            "https://example.com/Archive".to_owned()
        ])
    );
    assert!(
        super::known_feed_urls(&pool, user, "article", Some(&[]))
            .await
            .unwrap()
            .is_empty()
    );
}
