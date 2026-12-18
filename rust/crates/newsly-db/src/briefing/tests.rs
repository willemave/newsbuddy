use serde_json::json;
use sqlx::PgPool;

use super::{
    BriefingNarrationSelection, PrepareNarrationOutcome, mark_briefing_lens_read,
    mark_briefing_sources_read, prepare_briefing_narration,
};
use crate::AudioEpisodeProjection;

async fn seed(pool: &PgPool) {
    sqlx::raw_sql(
        r#"
        INSERT INTO users (id, apple_id, email, is_admin, is_active)
        VALUES (100, 'lens-audio', 'lens@example.com', false, true),
               (101, 'other-audio', 'other@example.com', false, true);
        INSERT INTO briefing_lenses (id, user_id, key, tier, title, deck, position, status, centroid_weight)
        VALUES (10, 100, 'ai', 'news', 'AI & Society', '', 0, 'active', 0),
               (20, 100, 'business', 'news', 'Business', '', 1, 'active', 0),
               (30, 100, 'empty', 'news', 'Empty', '', 2, 'active', 0),
               (40, 100, 'retired', 'news', 'Retired', '', 3, 'retired', 0);
        INSERT INTO news_items (id, ingest_key, visibility_scope, owner_user_id, status,
            summary_text, ingested_at, created_at)
        SELECT n, 'lens-audio-' || n, 'user', CASE WHEN n = 17 THEN 101 ELSE 100 END,
               'ready', 'Story ' || n, now(), now()
        FROM generate_series(1, 18) n;
        INSERT INTO briefing_segments (id, lens_id, user_id, blocks, markdown_raw, narration_text,
            source_keys, status, model, prompt_version, warnings, created_at)
        SELECT n, CASE WHEN n = 16 THEN 20 ELSE 10 END, 100, '[]', '', repeat('story ', 500),
               jsonb_build_array('news:' || n), CASE WHEN n = 18 THEN 'retired' ELSE 'active' END,
               'test', 'test', '[]', now() + n * interval '1 minute'
        FROM generate_series(1, 18) n;
        SELECT setval('briefing_segments_id_seq', 100);
        INSERT INTO news_item_read_status (user_id, news_item_id, read_at, created_at)
        VALUES (100, 1, now(), now());
        "#,
    ).execute(pool).await.expect("fixture");
}

#[sqlx::test]
async fn read_marks_cover_a_full_lens_and_retire_canonical_duplicates(pool: PgPool) {
    sqlx::raw_sql(
        r#"
        INSERT INTO users (id, apple_id, email, is_admin, is_active)
        VALUES (100, 'bulk-read', 'bulk@example.com', false, true),
               (101, 'other-reader', 'other@example.com', false, true);
        INSERT INTO briefing_lenses (id, user_id, key, tier, title, deck, position, status, centroid_weight)
        VALUES (10, 100, 'science', 'news', 'Science & Nature', '', 0, 'active', 0),
               (20, 100, 'business', 'news', 'Business', '', 1, 'active', 0),
               (30, 101, 'science', 'news', 'Science & Nature', '', 0, 'active', 0),
               (40, 100, 'articles', 'longform', 'Articles', '', 2, 'active', 0);
        INSERT INTO news_items (id, ingest_key, visibility_scope, status, ingested_at, created_at)
        SELECT n, 'bulk-read-' || n, 'global', 'ready', now(), now()
        FROM generate_series(1, 127) n;
        UPDATE news_items SET representative_news_item_id = 125 WHERE id IN (124, 126);
        INSERT INTO contents (id, content_type, url, title, source, status, content_metadata, is_aggregate)
        VALUES (301, 'article', 'https://example.com/301', 'Document', 'Publication', 'completed', '{}', false),
               (302, 'article', 'https://example.com/302', 'Read document', 'Publication', 'completed', '{}', false);
        INSERT INTO content_read_status (user_id, content_id, read_at) VALUES (100, 302, '2026-11-01T12:00:00Z');
        INSERT INTO briefing_segments (id, lens_id, user_id, blocks, markdown_raw, narration_text,
            source_keys, status, model, prompt_version, warnings)
        SELECT n, 10, 100, '[]', '', '',
               CASE WHEN n = 124 THEN '["news:124", "news:123"]'::jsonb ELSE jsonb_build_array('news:' || n) END,
               'active', 'test', 'test', '[]'
        FROM generate_series(1, 124) n;
        INSERT INTO briefing_segments (id, lens_id, user_id, blocks, markdown_raw, narration_text,
            source_keys, status, model, prompt_version, warnings)
        VALUES (200, 20, 100, '[]', '', '', '["news:126"]', 'degraded', 'test', 'test', '[]'),
               (201, 20, 100, '[]', '', '', '["news:126", "news:127"]', 'active', 'test', 'test', '[]'),
               (202, 20, 100, '[]', '', '', '["news:2147483648"]', 'active', 'test', 'test', '[]'),
               (203, 30, 101, '[]', '', '', '["news:1"]', 'active', 'test', 'test', '[]'),
               (204, 20, 100, '[]', '', '', '[]', 'active', 'test', 'test', '[]'),
               (205, 20, 100, '[]', '', '', '["news:126", "unknown:1"]', 'active', 'test', 'test', '[]'),
               (206, 40, 100, '[]', '', '', '["content:301", "content:302", "news:126"]', 'active', 'test', 'test', '[]'),
               (207, 20, 100, '[]', '', '', '{"news:126":true}', 'active', 'test', 'test', '[]'),
               (208, 20, 100, '[]', '', '', '["news:bad"]', 'active', 'test', 'test', '[]'),
               (209, 20, 100, '[]', '', '', '["content:99999999999999999999999"]', 'active', 'test', 'test', '[]'),
               (210, 20, 100, '[]', '', '', '[null]', 'active', 'test', 'test', '[]');
        INSERT INTO news_item_read_status (user_id, news_item_id, read_at, created_at)
        VALUES (100, 124, now(), now());
        "#,
    )
    .execute(&pool)
    .await
    .expect("bulk-read fixture");

    let mut transaction = pool.begin().await.unwrap();
    let first = mark_briefing_sources_read(
        &mut transaction,
        100,
        &["news:1".to_owned(), "news:2147483648".to_owned()],
    )
    .await
    .unwrap();
    assert_eq!((first.marked, first.retired, first.version), (1, 2, 1));
    transaction.commit().await.unwrap();

    let mut transaction = pool.begin().await.unwrap();
    let bulk = mark_briefing_lens_read(&mut transaction, 100, "science")
        .await
        .unwrap()
        .unwrap();
    assert_eq!((bulk.marked, bulk.retired, bulk.version), (122, 123, 2));
    transaction.commit().await.unwrap();
    let representative_read: bool = sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM news_item_read_status WHERE user_id = 100 AND news_item_id = 125)",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert!(representative_read);

    for (lens_key, expected) in [("science", (0, 0, 2)), ("articles", (2, 1, 3))] {
        let mut transaction = pool.begin().await.unwrap();
        let result = mark_briefing_lens_read(&mut transaction, 100, lens_key)
            .await
            .unwrap()
            .unwrap();
        assert_eq!((result.marked, result.retired, result.version), expected);
        transaction.commit().await.unwrap();
    }

    let remaining: Vec<i32> = sqlx::query_scalar(
        "SELECT id FROM briefing_segments WHERE status <> 'retired' ORDER BY id",
    )
    .fetch_all(&pool)
    .await
    .unwrap();
    assert_eq!(remaining, [201, 202, 203, 204, 205, 207, 208, 209, 210]);
    let read_ids: Vec<i32> = sqlx::query_scalar(
        "SELECT news_item_id FROM news_item_read_status WHERE user_id = 100 ORDER BY news_item_id",
    )
    .fetch_all(&pool)
    .await
    .unwrap();
    assert_eq!(read_ids, (1..=126).collect::<Vec<_>>());
    let original_content_mark: bool = sqlx::query_scalar(
        "SELECT read_at = '2026-11-01T12:00:00Z' FROM content_read_status WHERE user_id = 100 AND content_id = 302",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert!(original_content_mark);
}

async fn prepare(
    pool: &PgPool,
    selection: BriefingNarrationSelection,
) -> Vec<AudioEpisodeProjection> {
    let mut tx = pool.begin().await.expect("transaction");
    let outcome = prepare_briefing_narration(&mut tx, 100, &selection, true)
        .await
        .expect("prepare");
    tx.commit().await.expect("commit");
    let PrepareNarrationOutcome::Ready(episodes) = outcome else {
        panic!("expected ready narration");
    };
    episodes
}

fn planned_keys(episodes: &[AudioEpisodeProjection]) -> Vec<String> {
    episodes
        .iter()
        .flat_map(|episode| {
            episode.source_snapshot["source_keys"]
                .as_array()
                .expect("keys")
                .iter()
                .map(|key| key.as_str().expect("source key").to_owned())
        })
        .collect()
}

#[sqlx::test]
async fn adapted_lens_narration_is_complete_scoped_and_reuses_immutable_audio(pool: PgPool) {
    seed(&pool).await;
    let chapters = prepare(
        &pool,
        BriefingNarrationSelection::AdaptedLens("ai".to_owned()),
    )
    .await;
    // More than the API's 12-segment page, newest first. Excludes read, inaccessible,
    // retired, and other-lens sources before computing windows.
    let expected = (2..=15)
        .rev()
        .map(|id| format!("news:{id}"))
        .collect::<Vec<_>>();
    assert_eq!(planned_keys(&chapters), expected);
    assert_eq!(chapters.len(), 14);
    for (index, chapter) in chapters.iter().enumerate() {
        assert_eq!(
            chapter.chapter_index,
            Some(i32::try_from(index).expect("index"))
        );
        assert_eq!(chapter.source_snapshot["scope"], "lens");
        assert_eq!(chapter.source_snapshot["lens_key"], "ai");
        assert_eq!(chapter.source_snapshot["lens_title"], "AI & Society");
        assert_eq!(chapter.source_snapshot["lens_tier"], "news");
        assert!(chapter.script_text.is_none());
        assert!(chapter.source_snapshot.get("script_text").is_none());
        assert_eq!(
            chapter.source_snapshot["items"]
                .as_array()
                .expect("items")
                .len(),
            1
        );
    }
    let first_id = chapters[0].id;
    sqlx::query("UPDATE audio_episodes SET status = 'completed', script_text = 'Immutable script', audio_storage_path = '/test/audio.mp3' WHERE id = $1::bigint")
        .bind(first_id).execute(&pool).await.expect("complete first chapter");
    let reused = prepare(
        &pool,
        BriefingNarrationSelection::AdaptedLens("ai".to_owned()),
    )
    .await;
    assert_eq!(
        reused.iter().map(|e| e.id).collect::<Vec<_>>(),
        chapters.iter().map(|e| e.id).collect::<Vec<_>>()
    );
    assert_eq!(reused[0].script_text.as_deref(), Some("Immutable script"));
    assert_eq!(reused[0].status, "completed");

    let business = prepare(
        &pool,
        BriefingNarrationSelection::AdaptedLens("business".to_owned()),
    )
    .await;
    assert_eq!(planned_keys(&business), ["news:16"]);
    assert_ne!(business[0].episode_group_id, chapters[0].episode_group_id);
    let old_program = prepare(&pool, BriefingNarrationSelection::NewsProgram).await;
    assert!(planned_keys(&old_program).contains(&"news:16".to_owned()));
    assert_ne!(
        old_program[0].episode_group_id,
        chapters[0].episode_group_id
    );
    let legacy = prepare(&pool, BriefingNarrationSelection::Lens("ai".to_owned())).await;
    assert!(legacy[0].script_text.is_some());
    assert!(legacy[0].source_snapshot.get("scope").is_none());
    assert_ne!(legacy[0].episode_group_id, chapters[0].episode_group_id);

    // Generation has not changed read state. Completion owns only the stored window.
    let read_before: i64 =
        sqlx::query_scalar("SELECT count(*) FROM news_item_read_status WHERE user_id = 100")
            .fetch_one(&pool)
            .await
            .expect("read count");
    assert_eq!(read_before, 1);
    let mut tx = pool.begin().await.expect("transaction");
    let episode = crate::find_user_audio_episode(&pool, 100, first_id)
        .await
        .expect("episode query")
        .expect("episode");
    assert!(
        crate::mark_audio_episode_sources_read(
            &mut tx,
            &episode,
            crate::AudioEpisodeReadTrigger::Play
        )
        .await
        .expect("play does not mark read")
        .is_none()
    );
    crate::mark_audio_episode_sources_read(
        &mut tx,
        &episode,
        crate::AudioEpisodeReadTrigger::Finish,
    )
    .await
    .expect("chapter read marks");
    tx.commit().await.expect("commit read marks");
    let read: Vec<i32> = sqlx::query_scalar(
        "SELECT news_item_id FROM news_item_read_status WHERE user_id = 100 ORDER BY news_item_id",
    )
    .fetch_all(&pool)
    .await
    .expect("read keys");
    assert_eq!(read, [1, 15]);
}

#[sqlx::test]
async fn adapted_lens_narration_never_falls_back_for_empty_or_inaccessible_lenses(pool: PgPool) {
    seed(&pool).await;
    for (user_id, key, empty) in [
        (100, "empty", true),
        (100, "missing", false),
        (100, "retired", false),
        (101, "ai", false),
    ] {
        let mut tx = pool.begin().await.expect("transaction");
        let outcome = prepare_briefing_narration(
            &mut tx,
            user_id,
            &BriefingNarrationSelection::AdaptedLens(key.to_owned()),
            true,
        )
        .await
        .expect("prepare");
        if empty {
            assert!(matches!(outcome, PrepareNarrationOutcome::Empty));
        } else {
            assert!(matches!(outcome, PrepareNarrationOutcome::LensNotFound));
        }
        tx.commit().await.expect("commit");
    }
    let count: i64 = sqlx::query_scalar("SELECT count(*) FROM audio_episodes")
        .fetch_one(&pool)
        .await
        .expect("episode count");
    assert_eq!(count, 0);
}

#[sqlx::test]
async fn adapted_lens_narration_uses_document_chapters_for_articles_and_podcasts(pool: PgPool) {
    seed(&pool).await;
    for (id, tier, kind) in [(50_i32, "longform", "article"), (60, "audio", "podcast")] {
        sqlx::query("INSERT INTO briefing_lenses (id, user_id, key, tier, title, deck, position, status, centroid_weight) VALUES ($1, 100, $2, $3, $2, '', $1, 'active', 0)")
            .bind(id).bind(kind).bind(tier).execute(&pool).await.expect("document lens");
        for offset in 0..2 {
            let content_id = id + offset;
            sqlx::query("INSERT INTO contents (id, content_type, url, title, source, status, content_metadata, is_aggregate) VALUES ($1, $2, $3, $4, 'Publication', 'completed', $5, false)")
                .bind(content_id).bind(kind).bind(format!("https://example.com/{content_id}"))
                .bind(format!("Document {content_id}"))
                .bind(json!({"summary": {"overview": "Long source context"}, "image_generated_at": "2026-09-05T12:00:00Z", "image_url": "/image.png"}))
                .execute(&pool).await.expect("content");
            sqlx::query("INSERT INTO content_status (user_id, content_id, status) VALUES (100, $1, 'inbox')")
                .bind(content_id).execute(&pool).await.expect("membership");
            sqlx::query("INSERT INTO briefing_segments (lens_id, user_id, blocks, markdown_raw, narration_text, source_keys, status, model, prompt_version, warnings) VALUES ($1, 100, '[]', '', 'Short visible prose', $2, 'active', 'test', 'test', '[]')")
                .bind(id).bind(json!([format!("content:{content_id}")])).execute(&pool).await.expect("segment");
        }
        let chapters = prepare(
            &pool,
            BriefingNarrationSelection::AdaptedLens(kind.to_owned()),
        )
        .await;
        assert_eq!(chapters.len(), 2);
        let original = chapters[0].clone();
        for chapter in chapters {
            assert!(chapter.title.starts_with("Document "));
            assert_eq!(chapter.source_snapshot["lens_tier"], tier);
            assert_eq!(
                chapter.source_snapshot["source_keys"]
                    .as_array()
                    .map(Vec::len),
                Some(1)
            );
            assert_eq!(
                chapter.source_snapshot["items"][0]["source_name"],
                "Publication"
            );
            assert!(chapter.script_text.is_none());
        }
        let content_id = original.source_snapshot["read_on_play"]["content_ids"][0]
            .as_i64()
            .unwrap();
        sqlx::query("UPDATE audio_episodes SET status='completed', audio_storage_path='existing.mp3' WHERE id=$1::bigint")
            .bind(original.id).execute(&pool).await.unwrap();
        sqlx::query("UPDATE contents SET content_metadata=jsonb_set(content_metadata::jsonb, '{summary,title}', '\"Reader headline\"'::jsonb) WHERE id=$1::bigint")
            .bind(content_id).execute(&pool).await.unwrap();
        let replay = prepare(
            &pool,
            BriefingNarrationSelection::AdaptedLens(kind.to_owned()),
        )
        .await;
        let reused = replay
            .iter()
            .find(|chapter| chapter.id == original.id)
            .expect("title-only changes reuse audio");
        assert_eq!(reused.title, "Reader headline");
        assert_eq!(reused.episode_group_id, original.episode_group_id);
        assert_eq!(reused.source_snapshot, original.source_snapshot);
        assert_eq!(reused.status, "completed");
        assert_eq!(reused.audio_storage_path.as_deref(), Some("existing.mp3"));
        // Playback may finish after the edition that supplied this snapshot has retired.
        sqlx::query("UPDATE briefing_segments SET status='retired' WHERE lens_id = $1")
            .bind(id)
            .execute(&pool)
            .await
            .unwrap();
        let episode = crate::find_user_audio_episode(&pool, 100, original.id)
            .await
            .unwrap()
            .unwrap();
        let mut tx = pool.begin().await.unwrap();
        let first = crate::mark_audio_episode_sources_read(
            &mut tx,
            &episode,
            crate::AudioEpisodeReadTrigger::Finish,
        )
        .await
        .unwrap()
        .unwrap();
        let replay = crate::mark_audio_episode_sources_read(
            &mut tx,
            &episode,
            crate::AudioEpisodeReadTrigger::Finish,
        )
        .await
        .unwrap()
        .unwrap();
        assert_eq!(first.marked, 1);
        assert_eq!(
            (replay.marked, replay.retired, replay.version),
            (0, 0, first.version)
        );
        tx.commit().await.unwrap();
    }
}

#[sqlx::test]
async fn narration_retry_preserves_original_chapters_after_sources_are_read(pool: PgPool) {
    seed(&pool).await;
    let chapters = prepare(
        &pool,
        BriefingNarrationSelection::AdaptedLens("ai".to_owned()),
    )
    .await;
    let group = chapters[0].episode_group_id.as_deref().expect("group");
    sqlx::query("UPDATE audio_episodes SET status = CASE WHEN id = $1::bigint THEN 'completed' WHEN id = $2::bigint THEN 'processing' ELSE 'failed' END, script_text = 'Saved script', error_message = 'Failed synthesis' WHERE episode_group_id = $3")
        .bind(chapters[0].id).bind(chapters[2].id).bind(group).execute(&pool).await.expect("chapter states");
    sqlx::query("INSERT INTO news_item_read_status (user_id, news_item_id, read_at, created_at) VALUES (100, 15, now(), now())")
        .execute(&pool).await.expect("first source consumed");
    let fresh = prepare(
        &pool,
        BriefingNarrationSelection::AdaptedLens("ai".to_owned()),
    )
    .await;
    assert_ne!(fresh[0].episode_group_id.as_deref(), Some(group));
    let mut tx = pool.begin().await.expect("transaction");
    assert!(
        super::retry_briefing_narration(&mut tx, 101, group)
            .await
            .expect("wrong owner")
            .is_empty()
    );
    let retry = super::retry_briefing_narration(&mut tx, 100, group)
        .await
        .expect("retry");
    assert_eq!(
        retry.iter().map(|c| c.id).collect::<Vec<_>>(),
        chapters.iter().map(|c| c.id).collect::<Vec<_>>()
    );
    assert_eq!(retry[0].status, "completed");
    assert_eq!(retry[1].status, "pending");
    assert_eq!(retry[2].status, "processing");
    assert!(retry[1].error_message.is_none());
    for (before, after) in chapters.iter().zip(&retry) {
        assert_eq!(before.source_snapshot, after.source_snapshot);
        assert_eq!(before.chapter_index, after.chapter_index);
        assert_eq!(after.script_text.as_deref(), Some("Saved script"));
    }
    let again = super::retry_briefing_narration(&mut tx, 100, group)
        .await
        .expect("repeat retry");
    assert_eq!(
        again.iter().map(|c| (&c.status, c.id)).collect::<Vec<_>>(),
        retry.iter().map(|c| (&c.status, c.id)).collect::<Vec<_>>()
    );
    tx.rollback().await.expect("rollback");
    let rolled_back = super::load_briefing_narration(&pool, 100, group)
        .await
        .expect("original");
    assert_eq!(rolled_back[1].status, "failed");
}

#[sqlx::test]
async fn briefing_read_retries_preserve_timestamps_and_the_current_version(pool: PgPool) {
    sqlx::raw_sql(
        r#"
        INSERT INTO users (id, apple_id, email, is_admin, is_active)
        VALUES (100, 'reader', 'reader@example.com', false, true),
               (101, 'other', 'other@example.com', false, true);
        INSERT INTO briefing_lenses (id, user_id, key, tier, title, deck, position, status, centroid_weight)
        VALUES (10, 100, 'articles', 'longform', 'Articles', '', 0, 'active', 0),
               (11, 101, 'articles', 'longform', 'Articles', '', 0, 'active', 0);
        INSERT INTO contents (id, content_type, url, status, content_metadata, is_aggregate)
        SELECT n, 'article', 'https://example.com/' || n, 'completed', '{}', false
        FROM generate_series(1,4) n;
        INSERT INTO briefing_segments (lens_id, user_id, blocks, markdown_raw, narration_text,
            source_keys, status, model, prompt_version, warnings)
        VALUES (10, 100, '[]', '', '', '["content:1"]', 'active', 'test', '1', '[]'),
               (10, 100, '[]', '', '', '["content:2"]', 'retired', 'test', '1', '[]'),
               (11, 101, '[]', '', '', '["content:3"]', 'active', 'test', '1', '[]'),
               (10, 100, '[]', '', '', '{"content:4":true}', 'active', 'test', '1', '[]');
        "#,
    ).execute(&pool).await.unwrap();
    let keys = ["content:1", "content:1", "content:3", "content:4"].map(str::to_owned);
    let mut tx = pool.begin().await.unwrap();
    let first = mark_briefing_sources_read(&mut tx, 100, &keys)
        .await
        .unwrap();
    assert_eq!((first.marked, first.retired, first.version), (1, 1, 1));
    tx.commit().await.unwrap();
    sqlx::query(
        "UPDATE content_read_status SET read_at = '2026-11-01T00:00:00Z' WHERE user_id=100",
    )
    .execute(&pool)
    .await
    .unwrap();
    let mut tx = pool.begin().await.unwrap();
    let repeated = mark_briefing_sources_read(&mut tx, 100, &keys)
        .await
        .unwrap();
    assert_eq!(
        (repeated.marked, repeated.retired, repeated.version),
        (0, 0, 1)
    );
    // Exercise the large-batch join with retired, foreign, invalid and absent keys.
    let batch = (2..=35)
        .map(|id| format!("content:{id}"))
        .collect::<Vec<_>>();
    let historical = mark_briefing_sources_read(&mut tx, 100, &batch)
        .await
        .unwrap();
    assert_eq!(
        (historical.marked, historical.retired, historical.version),
        (1, 0, 2)
    );
    tx.commit().await.unwrap();
    let read: Vec<(i32, bool)> = sqlx::query_as(
        "SELECT content_id, read_at = '2026-11-01T00:00:00Z' FROM content_read_status
         WHERE user_id = 100 ORDER BY content_id",
    )
    .fetch_all(&pool)
    .await
    .unwrap();
    assert_eq!(read, [(1, true), (2, false)]);
}

#[sqlx::test]
async fn story_group_projection_mode_switching_keyset_and_l1_read_retirement(pool: PgPool) {
    sqlx::raw_sql(
        r#"
        INSERT INTO users (id, apple_id, email, is_admin, is_active)
        VALUES (200, 'story-list-user', 'storylist@example.com', false, true);
        INSERT INTO briefing_states (user_id, version, masthead_title, masthead_deck)
        VALUES (200, 1, 'The Unread Times', 'Deck');
        INSERT INTO briefing_lenses (id, user_id, key, tier, title, deck, position, status, centroid_weight)
        VALUES (50, 200, 'ai-hw', 'news', 'AI Hardware', 'Hardware news', 0, 'active', 1);
        INSERT INTO news_items (
            id, ingest_key, visibility_scope, owner_user_id, platform, source_label,
            article_url, article_domain, representative_news_item_id, status,
            summary_text, raw_metadata, published_at, ingested_at, created_at
        )
        VALUES
            (10, 'sg-10', 'user', 200, 'hackernews', 'Hacker News',
             'https://jeffgeerling.com/ai-box', 'jeffgeerling.com', NULL, 'ready',
             'Lead story', '{"article":{"title":"Compact AI hardware","source_domain":"jeffgeerling.com"}}'::jsonb,
             '2026-12-17T10:00:00', '2026-12-17T10:00:00', '2026-12-17T10:00:00'),
            (11, 'sg-11', 'user', 200, 'techmeme', 'Techmeme',
             'https://jeffgeerling.com/ai-box?utm_source=tm', 'jeffgeerling.com', 10, 'ready',
             'Same URL relay', '{"article":{"title":"Compact AI hardware relay","source_domain":"jeffgeerling.com"}}'::jsonb,
             '2026-12-17T10:05:00', '2026-12-17T10:05:00', '2026-12-17T10:05:00'),
            (12, 'sg-12', 'user', 200, 'techmeme', 'Techmeme',
             'https://theverge.com/mini-nas', 'theverge.com', 10, 'ready',
             'Verge take', '{"article":{"title":"Mini NASes marry NVMe","source_domain":"theverge.com"}}'::jsonb,
             '2026-12-17T10:10:00', '2026-12-17T10:10:00', '2026-12-17T10:10:00'),
            (13, 'sg-13', 'user', 200, 'techmeme', 'Techmeme',
             'https://arstechnica.com/power-costs', 'arstechnica.com', 10, 'ready',
             'Ars take', '{"article":{"title":"Small-cluster power costs","source_domain":"arstechnica.com"}}'::jsonb,
             '2026-12-17T10:15:00', '2026-12-17T10:15:00', '2026-12-17T10:15:00'),
            (14, 'sg-14', 'user', 200, 'techmeme', 'Techmeme',
             'https://theverge.com/mini-nas-followup', 'theverge.com', 10, 'ready',
             'Verge followup', '{"article":{"title":"Verge followup","source_domain":"theverge.com"}}'::jsonb,
             '2026-12-17T10:20:00', '2026-12-17T10:20:00', '2026-12-17T10:20:00'),
            (20, 'sg-20', 'user', 200, 'hackernews', 'Hacker News',
             'https://wired.com/edge-module', 'wired.com', NULL, 'ready',
             'L2 sibling', '{"article":{"title":"Edge module review","source_domain":"wired.com"}}'::jsonb,
             '2026-12-17T09:50:00', '2026-12-17T09:50:00', '2026-12-17T09:50:00'),
            (30, 'sg-30', 'user', 200, 'hackernews', 'Hacker News',
             'https://example.org/older', 'example.org', NULL, 'ready',
             'Older story', '{"article":{"title":"Older story","source_domain":"example.org"}}'::jsonb,
             '2026-12-17T08:00:00', '2026-12-17T08:00:00', '2026-12-17T08:00:00');
        INSERT INTO briefing_segments (
            id, lens_id, user_id, segment_kind, blocks, markdown_raw, narration_text,
            source_keys, event_groups, status, model, prompt_version, warnings, created_at
        )
        VALUES
            (501, 50, 200, 'story_group', '[]'::jsonb, 'Compact AI hardware', 'Compact AI hardware narration',
             '["news:10","news:20"]'::jsonb, '[["news:10","news:20"]]'::jsonb, 'active', 'deterministic', 'v1', '[]'::jsonb,
             '2026-12-17T10:30:00'),
            (500, 50, 200, 'story_group', '[]'::jsonb, 'Older story', 'Older story narration',
             '["news:30"]'::jsonb, '[["news:30"]]'::jsonb, 'active', 'deterministic', 'v1', '[]'::jsonb,
             '2026-12-17T08:30:00');
        INSERT INTO briefing_news_roundups (
            id, lens_id, user_id, story_segment_ids, blocks, markdown_raw, narration_text,
            source_keys, event_groups, status, model, prompt_version, warnings, created_at
        )
        VALUES (
            901, 50, 200, ARRAY[501,500]::bigint[],
            '[{"type":"passage","paragraphs":[{"runs":[{"kind":"text","text":"Composed roundup"}]}]}]'::jsonb,
            'Composed roundup', 'Composed roundup',
            '["news:10","news:20","news:30"]'::jsonb, '[["news:10","news:20"],["news:30"]]'::jsonb,
            'active', 'test-llm', 'v1', '[]'::jsonb, '2026-12-17T10:35:00'
        );
        "#,
    )
    .execute(&pool)
    .await
    .expect("story group fixture");

    // 1. Default reading_experience is 'stories'.
    let index = super::load_briefing_index(&pool, 200).await.unwrap();
    assert_eq!(index.reading_experience, "stories");
    assert_eq!(index.segments.len(), 2);

    // 2. Story group page 1 (limit=1) returns distinct-publisher count and 2 distinct-publisher related lines.
    let page1 = super::load_briefing_lens_page(&pool, 200, "ai-hw", Some(1), None)
        .await
        .unwrap()
        .unwrap();
    assert_eq!(page1.reading_experience, "stories");
    assert!(page1.has_more);
    assert_eq!(page1.segments.len(), 1);
    let seg = &page1.segments[0];
    assert_eq!(seg.kind, "story_group");
    let group = seg.story_group.as_ref().expect("story group metadata");
    assert_eq!(group.lead_source_key, "news:10");
    // Distinct domains: jeffgeerling.com, theverge.com, arstechnica.com, wired.com = 4 (not 6 raw items!)
    assert_eq!(group.source_count, 4);
    assert_eq!(group.related_source_keys.len(), 2);
    // All related keys are present in page1.sources so iOS can render them directly.
    for related_key in &group.related_source_keys {
        assert!(
            page1.sources.contains_key(related_key),
            "missing {related_key}"
        );
    }

    // 3. Retire the anchor segment (501) and verify pure keyset cursor still fetches page 2 (500).
    let cursor = super::BriefingLensCursorProjection {
        lens_id: page1.lens.id,
        segment_id: seg.id,
        created_at: seg.created_at.naive_utc(),
        presentation: Some("stories".to_owned()),
    };
    sqlx::query("UPDATE briefing_segments SET status = 'retired' WHERE id = 501")
        .execute(&pool)
        .await
        .unwrap();
    let page2 = super::load_briefing_lens_page(&pool, 200, "ai-hw", Some(1), Some(&cursor))
        .await
        .unwrap()
        .unwrap();
    assert_eq!(page2.segments.len(), 1);
    assert_eq!(page2.segments[0].id, 500);
    assert!(!page2.has_more);

    // Restore segment 501 active for mode-switch and L1 read tests.
    sqlx::query("UPDATE briefing_segments SET status = 'active' WHERE id = 501")
        .execute(&pool)
        .await
        .unwrap();

    // 4. Flipping reading_experience via update_user_profile bumps briefing_states.version and switches lens body to prose_roundup.
    let mut tx = pool.begin().await.unwrap();
    let updated = crate::update_user_profile(
        &mut tx,
        200,
        &crate::UserProfilePatch {
            reading_experience: Some("briefing".to_owned()),
            ..Default::default()
        },
    )
    .await
    .unwrap()
    .unwrap();
    tx.commit().await.unwrap();
    assert_eq!(updated.reading_experience, "briefing");
    let briefing_page = super::load_briefing_lens_page(&pool, 200, "ai-hw", Some(10), None)
        .await
        .unwrap()
        .unwrap();
    assert_eq!(briefing_page.state.version, 2);
    assert_eq!(briefing_page.reading_experience, "briefing");
    assert_eq!(briefing_page.segments.len(), 1);
    assert_eq!(briefing_page.segments[0].id, 901);
    assert_eq!(briefing_page.segments[0].kind, "prose_roundup");
    assert!(briefing_page.segments[0].story_group.is_none());

    // 5. Using a 'stories' cursor under 'briefing' mode returns StaleCursor.
    let stale = super::load_briefing_lens_page(&pool, 200, "ai-hw", Some(10), Some(&cursor)).await;
    assert!(matches!(
        stale,
        Err(super::BriefingRepositoryError::StaleCursor)
    ));

    // 6. Marking L1 member news:12 + news:20 + news:30 read retires BOTH briefing_segments AND briefing_news_roundups.
    let mut tx = pool.begin().await.unwrap();
    let read_result = mark_briefing_sources_read(
        &mut tx,
        200,
        &[
            "news:12".to_owned(),
            "news:20".to_owned(),
            "news:30".to_owned(),
        ],
    )
    .await
    .unwrap();
    tx.commit().await.unwrap();
    assert!(read_result.retired >= 3);
    let active_roundups: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM briefing_news_roundups WHERE user_id = 200 AND status IN ('active', 'degraded')",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(active_roundups, 0);

    // 7. Related coverage opens L1 member detail and deduplicates canonical URLs while capping at limit.
    let l1_detail = crate::find_visible_news_item_detail(&pool, 200, 12)
        .await
        .unwrap();
    assert!(l1_detail.is_some(), "L1 member detail should be openable");
    let (related, total) = crate::load_news_related_coverage(&pool, 200, 10, 2)
        .await
        .unwrap();
    assert_eq!(related.len(), 2);
    // Excluding self (10) and same-URL relay (11), distinct URLs in L1 cluster are 12, 13, 14 = 3.
    assert_eq!(total, 3);
}
