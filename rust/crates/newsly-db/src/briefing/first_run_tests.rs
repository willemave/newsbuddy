use sqlx::PgPool;

use super::{
    BriefingNarrationSelection, PrepareNarrationOutcome, mark_briefing_lens_read,
    mark_briefing_sources_read, prepare_briefing_narration,
};

#[sqlx::test]
async fn first_run_exposes_warm_aggregator_news_and_persists_reads_until_real_lens_publishes(
    pool: PgPool,
) {
    sqlx::raw_sql(
        r#"
        INSERT INTO users (id, apple_id, email, is_admin, is_active, has_completed_onboarding)
        VALUES (301, 'apple-301', 'u301@example.com', FALSE, TRUE, TRUE);
        INSERT INTO user_scraper_configs (id, user_id, scraper_type, display_name, config, is_active)
        VALUES (301, 301, 'aggregator', 'Hacker News', '{"key":"hackernews"}'::json, TRUE);
        INSERT INTO briefing_lenses (id, user_id, key, tier, title, deck, position, status, centroid_weight)
        VALUES
            (310, 301, 'podcasts', 'audio', 'Podcasts', 'Audio', 0, 'active', 0),
            (311, 301, 'articles', 'longform', 'Articles', 'Articles', 1, 'active', 0);
        INSERT INTO onboarding_first_edition_runs (id, user_id, status, revision, started_at)
        VALUES (301, 301, 'active', 1, timezone('UTC', now()));
        INSERT INTO news_items (
            id, ingest_key, visibility_scope, platform, source_label,
            canonical_story_url, article_url, article_domain, representative_news_item_id,
            status, summary_text, raw_metadata, published_at, ingested_at, created_at
        ) VALUES
            (701, 'hn-701', 'global', 'hackernews', 'Hacker News',
             'https://example.com/a', 'https://example.com/a', 'example.com', NULL,
             'ready', 'First headline', '{"article":{"title":"First headline","source_domain":"example.com"}}'::jsonb,
             '2026-12-28T10:00:00', '2026-12-28T10:00:00', '2026-12-28T10:00:00'),
            (702, 'hn-702', 'global', 'hackernews', 'Hacker News',
             'https://example.com/b', 'https://example.com/b', 'example.com', NULL,
             'ready', 'Second headline', '{"article":{"title":"Second headline","source_domain":"example.com"}}'::jsonb,
             '2026-12-28T09:00:00', '2026-12-28T09:00:00', '2026-12-28T09:00:00'),
            (703, 'tm-703', 'global', 'techmeme', 'Techmeme',
             'https://example.com/c', 'https://example.com/c', 'example.com', NULL,
             'ready', 'Unsubscribed headline', '{"article":{"title":"Unsubscribed","source_domain":"example.com"}}'::jsonb,
             '2026-12-28T11:00:00', '2026-12-28T11:00:00', '2026-12-28T11:00:00');
        "#,
    )
    .execute(&pool)
    .await
    .expect("first run news fixture");

    // 1. Provisional News lens appears first with only the user's subscribed aggregator items.
    let index = super::load_briefing_index(&pool, 301).await.unwrap();
    assert_eq!(index.lenses[0].key, super::FIRST_RUN_NEWS_LENS_KEY);
    assert_eq!(index.lenses[0].tier, "news");
    let provisional_segments: Vec<_> = index
        .segments
        .iter()
        .filter(|s| s.lens_id == index.lenses[0].id)
        .collect();
    assert_eq!(provisional_segments.len(), 2);

    // 2. Provisional lens page hydrates story_group rows and sources cleanly.
    let page =
        super::load_briefing_lens_page(&pool, 301, super::FIRST_RUN_NEWS_LENS_KEY, Some(10), None)
            .await
            .unwrap()
            .expect("provisional news lens page");
    assert_eq!(page.segments.len(), 2);
    assert_eq!(page.segments[0].source_keys, vec!["news:701".to_owned()]);
    assert!(page.sources.contains_key("news:701"));
    assert!(!page.sources.contains_key("news:703"));

    // 3. Marking a provisional News item read persists to news_item_read_status and bumps version.
    let mut tx = pool.begin().await.unwrap();
    let mark = mark_briefing_sources_read(&mut tx, 301, &["news:701".to_owned()])
        .await
        .unwrap();
    tx.commit().await.unwrap();
    assert_eq!(mark.marked, 1);

    let after_read = super::load_briefing_index(&pool, 301).await.unwrap();
    assert!(after_read.read_source_keys.contains("news:701"));
    assert!(!after_read.read_source_keys.contains("news:702"));

    // 4. Once a real News lens is published, the provisional lens disappears cleanly.
    sqlx::query(
        "INSERT INTO briefing_lenses (id, user_id, key, tier, title, deck, position, status, centroid_weight) VALUES (312, 301, 'systems', 'news', 'Systems', 'Systems', 2, 'active', 0)",
    )
    .execute(&pool)
    .await
    .unwrap();
    let upgraded = super::load_briefing_index(&pool, 301).await.unwrap();
    assert!(
        !upgraded
            .lenses
            .iter()
            .any(|lens| lens.key == super::FIRST_RUN_NEWS_LENS_KEY)
    );
    let gone =
        super::load_briefing_lens_page(&pool, 301, super::FIRST_RUN_NEWS_LENS_KEY, Some(10), None)
            .await
            .unwrap();
    assert!(gone.is_none());
}

#[sqlx::test]
async fn onboarding_completion_clones_existing_feed_cards_synchronously(pool: PgPool) {
    sqlx::raw_sql(
        r#"
        INSERT INTO users (id, apple_id, email, is_admin, is_active, has_completed_onboarding)
        VALUES
            (401, 'apple-401', 'existing@example.com', FALSE, TRUE, TRUE),
            (402, 'apple-402', 'newuser@example.com', FALSE, TRUE, FALSE);
        INSERT INTO briefing_lenses (id, user_id, key, tier, title, deck, position, status, centroid_weight)
        VALUES (410, 401, 'articles', 'longform', 'Articles', 'Articles', 1, 'active', 0);
        INSERT INTO contents (id, content_type, url, title, source, status, is_aggregate, content_metadata, created_at)
        VALUES (
            801,
            'article',
            'https://semi.example.com/p/chips',
            'Chip supply update',
            'SemiAnalysis',
            'completed',
            FALSE,
            '{"feed_url":"https://semi.example.com/feed","image_generated_at":"2026-12-28T09:00:00Z","image_url":"/static/images/801.png"}'::json,
            '2026-12-28T09:00:00'
        );
        INSERT INTO briefing_segments (
            id, lens_id, user_id, segment_kind, blocks, markdown_raw, narration_text,
            source_keys, event_groups, status, model, prompt_version, interest_score, warnings, created_at
        ) VALUES (
            801, 410, 401, 'card',
            '[{"type":"passage","paragraphs":[{"runs":[{"kind":"text","text":"Reused card summary."}]}]}]'::jsonb,
            'Reused card summary.', 'Reused card summary.',
            '["content:801"]'::jsonb, '[["content:801"]]'::jsonb,
            'active', 'test-llm', 'briefing-card-v1', 4, '[]'::jsonb, '2026-12-28T09:05:00'
        );
        "#,
    )
    .execute(&pool)
    .await
    .expect("existing card fixture");

    let mut tx = pool.begin().await.unwrap();
    let projection = crate::complete_onboarding_selection(
        &mut tx,
        &crate::OnboardingCompletionInput {
            user_id: 402,
            discovery_run_id: None,
            selected_suggestion_ids: Vec::new(),
            news_filter_seed: None,
            sources: vec![crate::OnboardingCompletionSource {
                scraper_type: "substack".to_owned(),
                title: Some("SemiAnalysis".to_owned()),
                feed_url: "https://semi.example.com/feed".to_owned(),
                seed_feed_url: "https://semi.example.com".to_owned(),
                config: serde_json::json!({"feed_url": "https://semi.example.com/feed", "name": "SemiAnalysis"}),
            }],
            subreddits: Vec::new(),
            aggregators: Vec::new(),
            twitter_username: None,
        },
    )
    .await
    .unwrap();
    tx.commit().await.unwrap();

    let index = super::load_briefing_index(&pool, 402).await.unwrap();
    let articles_lens = index
        .lenses
        .iter()
        .find(|lens| lens.key == "articles")
        .expect("articles lens");
    let cloned_segments: Vec<_> = index
        .segments
        .iter()
        .filter(|segment| segment.lens_id == articles_lens.id)
        .collect();
    assert_eq!(cloned_segments.len(), 1);
    assert_eq!(
        cloned_segments[0].source_keys,
        vec!["content:801".to_owned()]
    );

    let tiers = crate::first_edition_progress::tiers(&pool, projection.first_edition_run_id)
        .await
        .unwrap();
    let longform = tiers.iter().find(|t| t.tier == "longform").unwrap();
    assert_eq!(longform.discovered, 1);
    assert_eq!(longform.ready, 1);
    assert_eq!(longform.processing, 0);
}

#[sqlx::test]
async fn first_run_provisional_news_paginates_marks_read_and_skips_zero_aggregator_users(
    pool: PgPool,
) {
    sqlx::raw_sql(
        r#"
        INSERT INTO users (id, apple_id, email, is_admin, is_active, has_completed_onboarding)
        VALUES
            (501, 'apple-501', 'u501@example.com', FALSE, TRUE, TRUE),
            (502, 'apple-502', 'u502@example.com', FALSE, TRUE, TRUE);
        INSERT INTO user_scraper_configs (id, user_id, scraper_type, display_name, config, is_active)
        VALUES (501, 501, 'aggregator', 'Hacker News', '{"key":"hackernews"}'::json, TRUE);
        INSERT INTO briefing_lenses (id, user_id, key, tier, title, deck, position, status, centroid_weight)
        VALUES
            (510, 501, 'articles', 'longform', 'Articles', 'Articles', 1, 'active', 0),
            (511, 502, 'articles', 'longform', 'Articles', 'Articles', 1, 'active', 0);
        INSERT INTO onboarding_first_edition_runs (id, user_id, status, revision, started_at)
        VALUES
            (501, 501, 'active', 1, timezone('UTC', now())),
            (502, 502, 'active', 1, timezone('UTC', now()));
        INSERT INTO news_items (
            id, ingest_key, visibility_scope, platform, source_label,
            canonical_story_url, article_url, article_domain, representative_news_item_id,
            status, summary_text, raw_metadata, published_at, ingested_at, created_at
        )
        SELECT
            900 + n,
            'hn-900-' || n,
            'global',
            'hackernews',
            'Hacker News',
            'https://example.com/story/' || n,
            'https://example.com/story/' || n,
            'example.com',
            NULL,
            'ready',
            'Story ' || n,
            jsonb_build_object('article', jsonb_build_object('title', 'Story ' || n, 'source_domain', 'example.com')),
            timestamp '2026-12-28 00:00:00' + (n * interval '1 minute'),
            timestamp '2026-12-28 00:00:00' + (n * interval '1 minute'),
            timestamp '2026-12-28 00:00:00' + (n * interval '1 minute')
        FROM generate_series(1, 15) AS n;
        "#,
    )
    .execute(&pool)
    .await
    .expect("pagination and zero-aggregator fixture");

    // 1. User 501 with 15 warm stories paginates cleanly with FIRST_RUN_NEWS_LENS_ID cursor.
    let page1 =
        super::load_briefing_lens_page(&pool, 501, super::FIRST_RUN_NEWS_LENS_KEY, Some(12), None)
            .await
            .unwrap()
            .expect("page 1");
    assert_eq!(page1.segments.len(), 12);
    assert!(page1.has_more);
    assert_eq!(page1.lens.id, super::FIRST_RUN_NEWS_LENS_ID);
    let last = page1.segments.last().unwrap();
    let cursor = super::BriefingLensCursorProjection {
        lens_id: page1.lens.id,
        segment_id: last.id,
        created_at: last.created_at.naive_utc(),
        presentation: Some(page1.reading_experience.clone()),
    };
    let page2 = super::load_briefing_lens_page(
        &pool,
        501,
        super::FIRST_RUN_NEWS_LENS_KEY,
        Some(12),
        Some(&cursor),
    )
    .await
    .unwrap()
    .expect("page 2");
    assert_eq!(page2.segments.len(), 3);
    assert!(!page2.has_more);

    // 2. Narration prep on news-first-run returns Empty (400), not LensNotFound (404).
    let mut tx = pool.begin().await.unwrap();
    let narration = prepare_briefing_narration(
        &mut tx,
        501,
        &BriefingNarrationSelection::Lens(super::FIRST_RUN_NEWS_LENS_KEY.to_owned()),
        true,
    )
    .await
    .unwrap();
    tx.commit().await.unwrap();
    assert_eq!(narration, PrepareNarrationOutcome::Empty);

    // 3. mark_briefing_lens_read on news-first-run marks all 15 warm items read.
    let mut tx = pool.begin().await.unwrap();
    let bulk = mark_briefing_lens_read(&mut tx, 501, super::FIRST_RUN_NEWS_LENS_KEY)
        .await
        .unwrap()
        .expect("bulk read");
    tx.commit().await.unwrap();
    assert_eq!(bulk.marked, 15);

    // 4. Zero-aggregator user 502 does NOT see an empty news-first-run lens.
    let zero_index = super::load_briefing_index(&pool, 502).await.unwrap();
    assert!(
        !zero_index
            .lenses
            .iter()
            .any(|lens| lens.key == super::FIRST_RUN_NEWS_LENS_KEY)
    );
    assert!(
        super::load_briefing_lens_page(&pool, 502, super::FIRST_RUN_NEWS_LENS_KEY, Some(10), None)
            .await
            .unwrap()
            .is_none()
    );
    let mut tx = pool.begin().await.unwrap();
    let denied = mark_briefing_sources_read(&mut tx, 502, &["news:915".to_owned()])
        .await
        .unwrap();
    tx.commit().await.unwrap();
    assert_eq!(denied.marked, 0);
}

#[sqlx::test]
async fn clone_existing_feed_cards_filters_degraded_failed_artwork_and_orders_chronologically(
    pool: PgPool,
) {
    sqlx::raw_sql(
        r#"
        INSERT INTO users (id, apple_id, email, is_admin, is_active, has_completed_onboarding)
        VALUES
            (601, 'apple-601', 'donor@example.com', FALSE, TRUE, TRUE),
            (602, 'apple-602', 'joiner@example.com', FALSE, TRUE, FALSE);
        INSERT INTO briefing_lenses (id, user_id, key, tier, title, deck, position, status, centroid_weight)
        VALUES (610, 601, 'articles', 'longform', 'Articles', 'Articles', 1, 'active', 0);
        INSERT INTO contents (id, content_type, url, title, source, status, is_aggregate, content_metadata, publication_date, created_at)
        VALUES
            (811, 'article', 'https://feed.example.com/1', 'Older Good', 'Feed', 'completed', FALSE,
             '{"feed_url":"https://feed.example.com/rss/","image_generated_at":"2026-12-27T09:00:00Z","image_url":"/static/images/811.png"}'::json,
             '2026-12-27T09:00:00', '2026-12-27T09:00:00'),
            (812, 'article', 'https://feed.example.com/2', 'Newer Good', 'Feed', 'completed', FALSE,
             '{"feed_url":"https://feed.example.com/rss","image_generated_at":"2026-12-28T09:00:00Z","image_url":"/static/images/812.png"}'::json,
             '2026-12-28T09:00:00', '2026-12-28T09:00:00'),
            (813, 'article', 'https://feed.example.com/3', 'Degraded Card', 'Feed', 'completed', FALSE,
             '{"feed_url":"https://feed.example.com/rss","image_generated_at":"2026-12-28T08:00:00Z","image_url":"/static/images/813.png"}'::json,
             '2026-12-28T08:00:00', '2026-12-28T08:00:00'),
            (814, 'article', 'https://feed.example.com/4', 'Failed Artwork', 'Feed', 'completed', FALSE,
             '{"feed_url":"https://feed.example.com/rss","artwork_status":"failed","image_generated_at":"2026-12-28T07:00:00Z","image_url":"/static/images/814.png"}'::json,
             '2026-12-28T07:00:00', '2026-12-28T07:00:00');
        INSERT INTO briefing_segments (
            id, lens_id, user_id, segment_kind, blocks, markdown_raw, narration_text,
            source_keys, event_groups, status, model, prompt_version, interest_score, warnings, created_at
        ) VALUES
            (811, 610, 601, 'card', '[]'::jsonb, 'Old', 'Old', '["content:811"]'::jsonb, '[["content:811"]]'::jsonb, 'retired', 'test', 'briefing-card-v1', 3, '[]'::jsonb, '2026-12-27T09:05:00'),
            (812, 610, 601, 'card', '[]'::jsonb, 'New', 'New', '["content:812"]'::jsonb, '[["content:812"]]'::jsonb, 'active', 'test', 'briefing-card-v1', 4, '[]'::jsonb, '2026-12-28T09:05:00'),
            (813, 610, 601, 'card', '[]'::jsonb, 'Deg', 'Deg', '["content:813"]'::jsonb, '[["content:813"]]'::jsonb, 'degraded', 'test', 'briefing-card-v1', 2, '[]'::jsonb, '2026-12-28T08:05:00'),
            (814, 610, 601, 'card', '[]'::jsonb, 'BadArt', 'BadArt', '["content:814"]'::jsonb, '[["content:814"]]'::jsonb, 'active', 'test', 'briefing-card-v1', 2, '[]'::jsonb, '2026-12-28T07:05:00');
        "#,
    )
    .execute(&pool)
    .await
    .expect("clone edge cases fixture");

    let mut tx = pool.begin().await.unwrap();
    crate::complete_onboarding_selection(
        &mut tx,
        &crate::OnboardingCompletionInput {
            user_id: 602,
            discovery_run_id: None,
            selected_suggestion_ids: Vec::new(),
            news_filter_seed: None,
            sources: vec![crate::OnboardingCompletionSource {
                scraper_type: "atom".to_owned(),
                title: Some("Feed".to_owned()),
                // Intentionally no trailing slash to test trailing-slash matching against content 811.
                feed_url: "https://feed.example.com/rss".to_owned(),
                seed_feed_url: "https://feed.example.com".to_owned(),
                config: serde_json::json!({"feed_url": "https://feed.example.com/rss"}),
            }],
            subreddits: Vec::new(),
            aggregators: Vec::new(),
            twitter_username: None,
        },
    )
    .await
    .unwrap();
    tx.commit().await.unwrap();

    let page = super::load_briefing_lens_page(&pool, 602, "articles", Some(10), None)
        .await
        .unwrap()
        .expect("articles page");
    let source_keys: Vec<&str> = page
        .segments
        .iter()
        .flat_map(|s| s.source_keys.iter().map(String::as_str))
        .collect();
    // Only 812 (newer) then 811 (older, matched across trailing slash); 813 degraded & 814 failed artwork excluded.
    assert_eq!(source_keys, vec!["content:812", "content:811"]);
}
