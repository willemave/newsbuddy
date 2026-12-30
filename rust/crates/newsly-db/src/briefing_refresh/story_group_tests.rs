use sqlx::PgPool;

use super::super::{
    BRIEFING_NEWS_PROMPT_VERSION, BriefingRefreshClaimFence, BriefingRefreshPublication,
    ComposedBriefingSegment, ComposedNewsRoundup, PlannedNewsStoryGroup,
    PublishBriefingStoryGroupsOutcome, Utc, apply_briefing_refresh, json,
    publish_briefing_story_groups,
};
use super::{insert_eligible_article, insert_news_backlog, prepare_refresh, test_config};

#[sqlx::test(migrations = false)]
async fn two_step_story_groups_and_group_fenced_roundups_survive_unrelated_read_bump(pool: PgPool) {
    crate::run_migrations(&pool).await.unwrap();
    let user_id = insert_eligible_article(&pool).await;
    insert_news_backlog(&pool, user_id, 4).await;
    let lens_id: i64 = sqlx::query_scalar(
        "INSERT INTO briefing_lenses(user_id,key,tier,title,deck,position,status,centroid_weight)
         VALUES($1::bigint::integer,'news-tech','news','Tech','Tech news',2,'active',1)
         RETURNING id::bigint",
    )
    .bind(user_id)
    .fetch_one(&pool)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO briefing_pending_sources(user_id,source_kind,source_id,lens_key,enqueued_at)
         SELECT $1::bigint::integer,'news',id,'news-tech',timezone('UTC',now()) - interval '1 hour'
         FROM news_items ORDER BY id",
    )
    .bind(user_id)
    .execute(&pool)
    .await
    .unwrap();

    let prepared = prepare_refresh(&pool, user_id).await;
    assert_eq!(prepared.news_group_batches.len(), 1);
    let batch = &prepared.news_group_batches[0];
    assert_eq!(batch.sources.len(), 4);

    let planned_groups: Vec<PlannedNewsStoryGroup> = batch
        .sources
        .iter()
        .zip(batch.pending_rows.iter())
        .map(|(source, pending)| PlannedNewsStoryGroup {
            lens: batch.lens.clone(),
            merge_target_segment_id: None,
            pending_rows: vec![pending.clone()],
            source_keys: vec![source.source_key.clone()],
            narration_text: source.title.clone(),
        })
        .collect();

    let claim_fence = BriefingRefreshClaimFence {
        locked_by: "briefing-test-worker".to_owned(),
        lease_token: "00000000-0000-4000-8000-000000000091".parse().unwrap(),
        retry_count: 0,
        executor_runtime: "rust".to_owned(),
        executor_version: 1,
        executor_namespace: "briefing_refresh".to_owned(),
    };

    // Stage 1: publish clustered story groups immediately.
    let mut tx = pool.begin().await.unwrap();
    let stage1 = publish_briefing_story_groups(
        &mut tx,
        &prepared,
        &claim_fence,
        &planned_groups,
        &[],
        &test_config(),
    )
    .await
    .unwrap();
    tx.commit().await.unwrap();
    let PublishBriefingStoryGroupsOutcome::Ready {
        prepared: prepared_stage2,
        published_groups,
        repaired_groups: _,
    } = stage1
    else {
        panic!("Stage 1 story group publication should succeed");
    };
    assert_eq!(published_groups, 4);
    assert_eq!(prepared_stage2.news_roundup_batches.len(), 1);
    let roundup_batch = &prepared_stage2.news_roundup_batches[0];
    assert_eq!(roundup_batch.story_groups.len(), 4);
    let remaining_pending: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM briefing_pending_sources WHERE user_id = $1::bigint AND source_kind = 'news'",
    )
    .bind(user_id)
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(remaining_pending, 0, "Stage 1 clears covered pending news");

    // Simulate an unrelated read mark bumping briefing_states.version while Stage 2 LLM prose runs.
    sqlx::query("UPDATE briefing_states SET version = version + 3 WHERE user_id = $1::bigint")
        .bind(user_id)
        .execute(&pool)
        .await
        .unwrap();

    // Stage 2: publish group-fenced prose roundup. Must succeed despite unrelated version bump!
    let all_keys: Vec<String> = roundup_batch
        .story_groups
        .iter()
        .flat_map(|group| group.source_keys.iter().cloned())
        .collect();
    let all_group_ids: Vec<i64> = roundup_batch
        .story_groups
        .iter()
        .map(|group| group.segment_id)
        .collect();
    let publication = BriefingRefreshPublication {
        append_segments: Vec::new(),
        compactions: Vec::new(),
        roundup_appends: vec![ComposedNewsRoundup {
            story_segment_ids: all_group_ids,
            segment: ComposedBriefingSegment {
                lens: roundup_batch.lens.clone(),
                blocks: json!([{"type":"passage","paragraphs":[{"runs":[{"kind":"text","text":"Tech roundup"}]}]}]),
                interest_score: None,
                markdown_raw: "Tech roundup".to_owned(),
                narration_text: "Tech roundup".to_owned(),
                source_keys: all_keys.clone(),
                event_groups: all_keys.iter().cloned().map(|k| vec![k]).collect(),
                model: "test-llm".to_owned(),
                prompt_version: BRIEFING_NEWS_PROMPT_VERSION.to_owned(),
            },
        }],
        roundup_compactions: Vec::new(),
        embedding_usage: Vec::new(),
        finalized_at: Utc::now(),
        prepared: prepared_stage2,
    };
    let mut tx = pool.begin().await.unwrap();
    let outcome = apply_briefing_refresh(&mut tx, &publication, &test_config())
        .await
        .unwrap();
    tx.commit().await.unwrap();
    assert!(
        !outcome.stale,
        "group-fenced roundup must not be discarded by unrelated version bump"
    );
    let persisted_roundups: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM briefing_news_roundups WHERE lens_id = $1::bigint AND status = 'active'",
    )
    .bind(lens_id)
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(persisted_roundups, 1);

    // Reading 1 of the 4 stories retires its story group, but MUST NOT trigger a paid LLM
    // roundup rewrite on the next refresh (Opus 5.5 H1 regression guard).
    let mut tx = pool.begin().await.unwrap();
    crate::mark_briefing_sources_read(&mut tx, user_id, std::slice::from_ref(&all_keys[0]))
        .await
        .unwrap();
    tx.commit().await.unwrap();
    let next_prepared = prepare_refresh(&pool, user_id).await;
    assert!(
        next_prepared.news_roundup_compactions.is_empty(),
        "partial reads must not queue paid LLM roundup rewrites"
    );
}

#[sqlx::test(migrations = false)]
async fn cross_batch_story_group_merge_updates_active_segment_and_handles_concurrent_retirement(
    pool: PgPool,
) {
    crate::run_migrations(&pool).await.unwrap();
    let user_id = insert_eligible_article(&pool).await;
    insert_news_backlog(&pool, user_id, 3).await;
    let lens_id: i64 = sqlx::query_scalar(
        "INSERT INTO briefing_lenses(user_id,key,tier,title,deck,position,status,centroid_weight)
         VALUES($1::bigint::integer,'news-tech','news','Tech','Tech news',2,'active',1)
         RETURNING id::bigint",
    )
    .bind(user_id)
    .fetch_one(&pool)
    .await
    .unwrap();
    let news_ids: Vec<i64> = sqlx::query_scalar("SELECT id::bigint FROM news_items ORDER BY id")
        .fetch_all(&pool)
        .await
        .unwrap();
    assert_eq!(news_ids.len(), 3);

    // Seed an active story_group containing news_ids[0] created 6 hours ago (inside 72h window).
    let existing_seg_id: i64 = sqlx::query_scalar(
        "INSERT INTO briefing_segments(
            lens_id,user_id,segment_kind,blocks,markdown_raw,narration_text,source_keys,event_groups,
            status,model,prompt_version,warnings,created_at,updated_at
         ) VALUES (
            $1::bigint::integer,$2::bigint::integer,'story_group','[]'::jsonb,'','Lead story',
            $3,$4,'active','deterministic','story-group-v1','[]'::jsonb,
            timezone('UTC',now()) - interval '6 hours', timezone('UTC',now()) - interval '6 hours'
         ) RETURNING id::bigint",
    )
    .bind(lens_id)
    .bind(user_id)
    .bind(json!([format!("news:{}", news_ids[0])]))
    .bind(json!([[format!("news:{}", news_ids[0])]]))
    .fetch_one(&pool)
    .await
    .unwrap();

    // Enqueue follow-up news_ids[1] in the same lens.
    sqlx::query(
        "INSERT INTO briefing_pending_sources(user_id,source_kind,source_id,lens_key,enqueued_at)
         VALUES($1::bigint::integer,'news',$2::bigint::integer,'news-tech',timezone('UTC',now()) - interval '1 hour')",
    )
    .bind(user_id)
    .bind(news_ids[1])
    .execute(&pool)
    .await
    .unwrap();

    let prepared = prepare_refresh(&pool, user_id).await;
    assert_eq!(prepared.news_group_batches.len(), 1);
    let batch = &prepared.news_group_batches[0];
    assert_eq!(
        batch.existing_story_groups.len(),
        1,
        "Append preparation must load recent active story groups in the lens"
    );
    assert_eq!(batch.existing_story_groups[0].segment_id, existing_seg_id);

    let claim_fence = BriefingRefreshClaimFence {
        locked_by: "briefing-test-worker".to_owned(),
        lease_token: "00000000-0000-4000-8000-000000000091".parse().unwrap(),
        retry_count: 0,
        executor_runtime: "rust".to_owned(),
        executor_version: 1,
        executor_namespace: "briefing_refresh".to_owned(),
    };
    let merged_keys = vec![
        format!("news:{}", news_ids[1]),
        format!("news:{}", news_ids[0]),
    ];
    let planned_merge = vec![PlannedNewsStoryGroup {
        lens: batch.lens.clone(),
        merge_target_segment_id: Some(existing_seg_id),
        pending_rows: batch.pending_rows.clone(),
        source_keys: merged_keys.clone(),
        narration_text: "Merged story".to_owned(),
    }];
    let mut tx = pool.begin().await.unwrap();
    let outcome = publish_briefing_story_groups(
        &mut tx,
        &prepared,
        &claim_fence,
        &planned_merge,
        &[],
        &test_config(),
    )
    .await
    .unwrap();
    tx.commit().await.unwrap();
    assert!(matches!(
        outcome,
        PublishBriefingStoryGroupsOutcome::Ready {
            published_groups: 1,
            ..
        }
    ));
    let (active_count, stored_keys): (i64, serde_json::Value) = sqlx::query_as(
        "SELECT count(*), (SELECT source_keys::jsonb FROM briefing_segments WHERE id = $1::bigint)
         FROM briefing_segments WHERE lens_id = $2::bigint AND segment_kind = 'story_group' AND status = 'active'",
    )
    .bind(existing_seg_id)
    .bind(lens_id)
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(
        active_count, 1,
        "merge updates the existing segment in place"
    );
    assert_eq!(stored_keys, json!(merged_keys));

    // Now enqueue news_ids[2], prepare a merge targeting existing_seg_id, and concurrently
    // retire existing_seg_id (simulating a user reading the story while Stage 1 ran).
    sqlx::query(
        "INSERT INTO briefing_pending_sources(user_id,source_kind,source_id,lens_key,enqueued_at)
         VALUES($1::bigint::integer,'news',$2::bigint::integer,'news-tech',timezone('UTC',now()) - interval '1 hour')
         ON CONFLICT (user_id, source_kind, source_id)
         DO UPDATE SET lens_key = EXCLUDED.lens_key, enqueued_at = EXCLUDED.enqueued_at",
    )
    .bind(user_id)
    .bind(news_ids[2])
    .execute(&pool)
    .await
    .unwrap();
    let prepared2 = prepare_refresh(&pool, user_id).await;
    let batch2 = &prepared2.news_group_batches[0];
    let mut tx = pool.begin().await.unwrap();
    crate::mark_briefing_sources_read(&mut tx, user_id, &merged_keys)
        .await
        .unwrap();
    tx.commit().await.unwrap();

    let planned_fallback = vec![PlannedNewsStoryGroup {
        lens: batch2.lens.clone(),
        merge_target_segment_id: Some(existing_seg_id),
        pending_rows: batch2.pending_rows.clone(),
        source_keys: vec![
            format!("news:{}", news_ids[2]),
            format!("news:{}", news_ids[1]),
        ],
        narration_text: "Fallback story".to_owned(),
    }];
    let mut tx = pool.begin().await.unwrap();
    let outcome2 = publish_briefing_story_groups(
        &mut tx,
        &prepared2,
        &claim_fence,
        &planned_fallback,
        &[],
        &test_config(),
    )
    .await
    .unwrap();
    tx.commit().await.unwrap();
    assert!(matches!(
        outcome2,
        PublishBriefingStoryGroupsOutcome::Ready {
            published_groups: 1,
            ..
        }
    ));
    let active_rows: Vec<(i64, serde_json::Value)> = sqlx::query_as(
        "SELECT id::bigint, source_keys::jsonb FROM briefing_segments
         WHERE lens_id = $1::bigint AND segment_kind = 'story_group' AND status = 'active'",
    )
    .bind(lens_id)
    .fetch_all(&pool)
    .await
    .unwrap();
    assert_eq!(active_rows.len(), 1);
    assert_ne!(
        active_rows[0].0, existing_seg_id,
        "retired target must stay retired"
    );
    assert_eq!(
        active_rows[0].1,
        json!([format!("news:{}", news_ids[2])]),
        "fallback inserts only the new unread pending item without reviving read stories"
    );
}

#[sqlx::test(migrations = false)]
async fn sweep_deadlines_follow_assignment_and_grouping_readiness(pool: PgPool) {
    crate::run_migrations(&pool).await.unwrap();
    let user_id = insert_eligible_article(&pool).await;
    insert_news_backlog(&pool, user_id, 3).await;
    let mut tx = pool.begin().await.unwrap();
    let mut config = test_config();
    config.window_min = 2;
    let insert = "INSERT INTO briefing_pending_sources(user_id,source_kind,source_id,enqueued_at)
                  SELECT $1::bigint::integer,'news',id,timezone('UTC',now()) - interval '120 seconds'
                  FROM news_items ORDER BY id LIMIT $2 OFFSET $3";
    sqlx::query(insert)
        .bind(user_id)
        .bind(2_i64)
        .bind(0_i64)
        .execute(&mut *tx)
        .await
        .unwrap();
    let delay = super::super::publication::next_sweep_delay(&mut tx, user_id, &config)
        .await
        .unwrap();
    assert!(
        (1370..=1380).contains(&delay),
        "unassigned pair due in {delay}s"
    );
    sqlx::query(insert)
        .bind(user_id)
        .bind(1_i64)
        .bind(2_i64)
        .execute(&mut *tx)
        .await
        .unwrap();
    config.window_min = 4;
    assert_eq!(
        super::super::publication::next_sweep_delay(&mut tx, user_id, &config)
            .await
            .unwrap(),
        0
    );
    sqlx::query(
        "INSERT INTO briefing_lenses(user_id,key,tier,title,deck,position,status,centroid_weight)
        VALUES($1::bigint::integer,'news-tech','news','Tech','Tech news',2,'active',1)",
    )
    .bind(user_id)
    .execute(&mut *tx)
    .await
    .unwrap();
    sqlx::query(
        "UPDATE briefing_pending_sources SET lens_key='news-tech' WHERE user_id=$1::bigint",
    )
    .bind(user_id)
    .execute(&mut *tx)
    .await
    .unwrap();
    assert_eq!(
        super::super::publication::next_sweep_delay(&mut tx, user_id, &config)
            .await
            .unwrap(),
        0
    );
}
