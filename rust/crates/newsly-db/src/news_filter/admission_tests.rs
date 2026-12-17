use super::*;
use crate::{BriefingRefreshMode, prepare_briefing_refresh};

async fn published(pool: &PgPool, user_id: i64, entries: &[(Value, &str)]) {
    let lens: i64 = sqlx::query_scalar(
        "INSERT INTO briefing_lenses(user_id,key,tier,title,deck,position,status,centroid_weight)
         VALUES($1::bigint::integer,'published','news','News','Published',5,'active',1)
         RETURNING id::bigint",
    )
    .bind(user_id)
    .fetch_one(pool)
    .await
    .unwrap();
    for (keys, status) in entries {
        sqlx::query(
            "INSERT INTO briefing_segments(lens_id,user_id,blocks,markdown_raw,narration_text,source_keys,status,model,prompt_version,warnings)
             VALUES($1::bigint::integer,$2::bigint::integer,'[]','Published','Published',$3,$4,'test','test','[]')"
        ).bind(lens).bind(user_id).bind(keys).bind(status).execute(pool).await.unwrap();
    }
}

#[sqlx::test]
async fn append_recognizes_all_legacy_publication_shapes_without_duplicate_seeds(pool: PgPool) {
    let owner = user(&pool, "legacy-shapes").await;
    let other = user(&pool, "independent").await;
    let ids = news(&pool, 6).await;
    let request = task(&pool, owner).await;
    let prepared = prepare(&pool, request, owner).await;
    assert!(store(&pool, request, owner, &prepared, false).await);
    let key = |index: usize| format!("news:{}", ids[index]);
    published(
        &pool,
        owner,
        &[
            (json!([key(0), key(0), null, 42]), "active"),
            (json!({(key(1)): true}), "degraded"),
            (json!(key(2)), "active"),
            (json!([key(3)]), "retired"),
        ],
    )
    .await;
    published(&pool, other, &[(json!([key(4)]), "active")]).await;

    let mut tx = pool.begin().await.unwrap();
    crate::briefing_refresh::preparation::seed_news_pending(&mut tx, owner, false)
        .await
        .unwrap();
    let pending: Vec<i64> = sqlx::query_scalar(
        "SELECT source_id::bigint FROM briefing_pending_sources WHERE user_id=$1::bigint ORDER BY id"
    ).bind(owner).fetch_all(&mut *tx).await.unwrap();
    assert_eq!(pending, ids[3..]);
}

#[sqlx::test]
async fn preparation_matches_canonical_admission_at_policy_and_evidence_boundaries(pool: PgPool) {
    let owner = user(&pool, "boundaries").await;
    let ids = news(&pool, 13).await;
    let request = task(&pool, owner).await;
    let lease: Uuid =
        sqlx::query_scalar("SELECT lease_token FROM processing_tasks WHERE id=$1::bigint")
            .bind(request)
            .fetch_one(&pool)
            .await
            .unwrap();
    published(
        &pool,
        owner,
        &[(json!([format!("news:{}", ids[10])]), "degraded")],
    )
    .await;
    for (mode, cohort) in [
        (BriefingRefreshMode::Append, false),
        (BriefingRefreshMode::Full, false),
        (BriefingRefreshMode::Append, true),
    ] {
        let mut tx = pool.begin().await.unwrap();
        news_filter_preferences::save(&mut tx, owner, 1, "Updated", true)
            .await
            .unwrap();
        if cohort {
            sqlx::query("INSERT INTO onboarding_first_edition_runs(user_id,status,revision,started_at) VALUES($1::bigint::integer,'active',1,timezone('UTC',now()))")
                .bind(owner).execute(&mut *tx).await.unwrap();
        }
        for (index, choice, probability) in [
            (0, "match", 0.01),
            (1, "no_match", 0.89),
            (2, "no_match", 0.90),
            (3, "insufficient_evidence", 0.95),
            (4, "match", 0.02),
            (5, "match", 0.02),
            (6, "match", 0.02),
            (7, "match", 0.02),
            (8, "match", 0.02),
            (10, "no_match", 0.99),
        ] {
            sqlx::query(
                "INSERT INTO news_filter_decisions(user_id,news_item_id,revision,input_hash,evaluator_version,choice,no_match_probability,probabilities)
                 SELECT $1::bigint::integer,n.id,$2,news_filter_input_hash(n),$3,$4,$5,'{}' FROM news_items n WHERE id=$6::bigint"
            ).bind(owner).bind(if index == 4 { 1_i64 } else { 2_i64 })
             .bind(if index == 5 { "old-evaluator" } else { EVALUATOR_VERSION })
             .bind(choice).bind(probability).bind(ids[index]).execute(&mut *tx).await.unwrap();
        }
        sqlx::query("UPDATE news_items SET summary_text='Edited' WHERE id=$1::bigint")
            .bind(ids[6])
            .execute(&mut *tx)
            .await
            .unwrap();
        sqlx::query(
            "UPDATE news_items SET published_at=timezone('UTC',now())-interval '7 days'
             - CASE WHEN id=$1::bigint THEN interval '0' ELSE interval '1 microsecond' END
             WHERE id=ANY($2::bigint[])",
        )
        .bind(ids[7])
        .bind([ids[7], ids[8], ids[10], ids[11]].as_slice())
        .execute(&mut *tx)
        .await
        .unwrap();
        let unavailable_ids = [ids[2], ids[9], ids[11]];
        let unavailable = sqlx::query_as(
            "SELECT id::bigint,news_filter_input_hash(n) FROM news_items n WHERE id=ANY($1::bigint[])"
        ).bind(unavailable_ids.as_slice()).fetch_all(&mut *tx).await.unwrap();
        let expected: Vec<i64> = sqlx::query_scalar(
            "SELECT n.id::bigint FROM news_items n
             WHERE news_filter_admits($1,n.id,n.id=ANY($2::bigint[]))
               AND ($3 OR n.id<>$4::bigint)
             ORDER BY COALESCE(n.published_at,n.ingested_at) DESC,n.id DESC",
        )
        .bind(owner)
        .bind(unavailable_ids.as_slice())
        .bind(mode == BriefingRefreshMode::Full)
        .bind(ids[10])
        .fetch_all(&mut *tx)
        .await
        .unwrap();
        prepare_briefing_refresh(
            &mut tx,
            request,
            owner,
            mode,
            &config(),
            &NewsFilterPass {
                revision: 2,
                unavailable,
                examined: true,
                more_work: false,
            },
            lease,
        )
        .await
        .unwrap();
        let actual: Vec<i64> = sqlx::query_scalar(
            "SELECT p.source_id::bigint FROM briefing_pending_sources p JOIN news_items n ON n.id=p.source_id
             WHERE p.user_id=$1::bigint AND p.filter_revision=2 AND p.filter_input_hash=news_filter_input_hash(n)
             ORDER BY p.id"
        ).bind(owner).fetch_all(&mut *tx).await.unwrap();
        assert_eq!(actual, expected, "{mode:?}, cohort={cohort}");
        assert!(actual.contains(&ids[7]));
        assert!(!actual.contains(&ids[2]));
        assert!(actual.contains(&ids[9]));
        tx.rollback().await.unwrap();
    }
}
