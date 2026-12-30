//! Final Briefing publication, compaction, retirement, and usage persistence.

use super::{
    BTreeMap, BTreeSet, BriefingCompactionKind, BriefingEmbeddingUsage,
    BriefingRefreshApplyOutcome, BriefingRefreshConfig, BriefingRefreshMode,
    BriefingRefreshPublication, BriefingRefreshRepositoryError, ComposedBriefingAppend,
    ComposedBriefingCompaction, ComposedBriefingSegment, ComposedNewsRoundup,
    ComposedNewsRoundupCompaction, DEFAULT_MASTHEAD_DECK, HashSet, NaiveDateTime, Postgres,
    PreparedBriefingRefresh, Transaction, Utc, Value, json,
    preparation::{ensure_state, lock_state},
    sources::{json_strings, load_eligible_sources_for_keys, u64_to_i32},
};

pub async fn apply_briefing_refresh(
    transaction: &mut Transaction<'static, Postgres>,
    publication: &BriefingRefreshPublication,
    config: &BriefingRefreshConfig,
) -> Result<BriefingRefreshApplyOutcome, BriefingRefreshRepositoryError> {
    let prepared = &publication.prepared;
    if !crate::news_filter::lock_active_user(transaction, prepared.user_id).await? {
        return Err(BriefingRefreshRepositoryError::ClaimOwnershipLost);
    }
    ensure_state(transaction, prepared.user_id, config).await?;
    let current_version = lock_state(transaction, prepared.user_id).await?;
    let version_stale = current_version != prepared.starting_version;
    let mut append_current = if version_stale {
        false
    } else {
        append_publication_is_current(transaction, prepared.user_id, &publication.append_segments)
            .await?
    };
    if prepared.mode == BriefingRefreshMode::Full && append_current {
        append_current = full_publication_preserves_coverage(
            transaction,
            prepared.user_id,
            &publication.append_segments,
        )
        .await?;
    }

    let mut appended = 0_usize;
    let mut compacted = 0_usize;
    let mut recomposed = 0_usize;
    if prepared.mode == BriefingRefreshMode::Full && append_current {
        compacted += sqlx::query(
            r#"
            UPDATE briefing_segments
            SET status = 'compacted', updated_at = timezone('UTC', clock_timestamp())
            WHERE user_id = $1::bigint
              AND segment_kind <> 'story_group'
              AND status IN ('active', 'degraded')
            "#,
        )
        .bind(prepared.user_id)
        .execute(&mut **transaction)
        .await?
        .rows_affected() as usize;
    }
    if append_current {
        for composed in &publication.append_segments {
            persist_segment(transaction, prepared, &composed.segment).await?;
            let ids = composed
                .pending_rows
                .iter()
                .map(|row| row.id)
                .collect::<Vec<_>>();
            let deleted = sqlx::query(
                "DELETE FROM briefing_pending_sources WHERE user_id = $1::bigint AND id = ANY($2::bigint[])",
            )
            .bind(prepared.user_id)
            .bind(&ids)
            .execute(&mut **transaction)
            .await?
            .rows_affected() as usize;
            if deleted != ids.len() {
                return Err(BriefingRefreshRepositoryError::PendingOwnershipLost);
            }
            appended += 1;
        }
    }
    if !version_stale {
        for plan in &publication.compactions {
            if compaction_is_current(transaction, prepared.user_id, plan).await? {
                if plan.kind == BriefingCompactionKind::StaleCard {
                    if append_current {
                        recompose_card(transaction, plan).await?;
                        recomposed += 1;
                    }
                    continue;
                }
                for segment in &plan.segments {
                    persist_segment(transaction, prepared, segment).await?;
                }
                let donor_ids = plan
                    .donors
                    .iter()
                    .map(|donor| donor.segment_id)
                    .collect::<Vec<_>>();
                compacted += sqlx::query(
                    r#"
                    UPDATE briefing_segments
                    SET status = 'compacted', updated_at = timezone('UTC', clock_timestamp())
                    WHERE user_id = $1::bigint AND id = ANY($2::bigint[])
                    "#,
                )
                .bind(prepared.user_id)
                .bind(&donor_ids)
                .execute(&mut **transaction)
                .await?
                .rows_affected() as usize;
            }
        }
    }
    let mut roundup_stale = false;
    if prepared.mode == BriefingRefreshMode::Full && !publication.roundup_appends.is_empty() {
        let roundups_current = roundups_are_fenced(
            transaction,
            prepared.user_id,
            &publication.roundup_appends,
            true,
        )
        .await?
            && full_roundups_preserve_coverage(
                transaction,
                prepared.user_id,
                &publication.roundup_appends,
            )
            .await?;
        if roundups_current {
            compacted += sqlx::query(
                r#"
                UPDATE briefing_news_roundups
                SET status = 'compacted', updated_at = timezone('UTC', clock_timestamp())
                WHERE user_id = $1::bigint AND status IN ('active', 'degraded')
                "#,
            )
            .bind(prepared.user_id)
            .execute(&mut **transaction)
            .await?
            .rows_affected() as usize;
            for roundup in &publication.roundup_appends {
                persist_news_roundup(transaction, prepared, roundup).await?;
                appended += 1;
            }
        } else {
            roundup_stale = true;
        }
    } else {
        // Stage 2 News prose roundups fence on their exact story_segment_ids rather than the
        // global Briefing version so reading an unrelated story never discards paid prose.
        for roundup in &publication.roundup_appends {
            if roundups_are_fenced(
                transaction,
                prepared.user_id,
                std::slice::from_ref(roundup),
                false,
            )
            .await?
            {
                persist_news_roundup(transaction, prepared, roundup).await?;
                appended += 1;
            } else {
                roundup_stale = true;
            }
        }
    }
    for plan in &publication.roundup_compactions {
        if roundup_compaction_is_current(transaction, prepared.user_id, plan).await? {
            for roundup in &plan.roundups {
                persist_news_roundup(transaction, prepared, roundup).await?;
            }
            compacted += sqlx::query(
                r#"
                UPDATE briefing_news_roundups
                SET status = 'compacted', updated_at = timezone('UTC', clock_timestamp())
                WHERE user_id = $1::bigint AND id = ANY($2::bigint[])
                "#,
            )
            .bind(prepared.user_id)
            .bind(&plan.donor_roundup_ids)
            .execute(&mut **transaction)
            .await?
            .rows_affected() as usize;
        }
    }
    persist_embedding_usage(transaction, publication).await?;
    let retired = retire_read_segments(transaction, prepared.user_id).await?;
    let idle_retired = retire_idle_lenses(transaction, prepared.user_id, config).await?;
    let visible_mutation = appended > 0
        || compacted > 0
        || recomposed > 0
        || retired > 0
        || idle_retired > 0
        || prepared.prepared_state_changed;
    let version = if visible_mutation {
        current_version.saturating_add(1)
    } else {
        current_version
    };
    let masthead_deck = if appended > 0 {
        Some(masthead_deck(transaction, prepared.user_id).await?)
    } else {
        None
    };
    sqlx::query(
        r#"
        UPDATE briefing_states
        SET version = $2,
            masthead_deck = COALESCE($3, masthead_deck)
        WHERE user_id = $1::bigint
        "#,
    )
    .bind(prepared.user_id)
    .bind(version)
    .bind(masthead_deck)
    .execute(&mut **transaction)
    .await?;
    if prepared.mode == BriefingRefreshMode::Sweep {
        sqlx::query(
            "UPDATE processing_tasks SET dedupe_key = NULL WHERE id = $1::bigint AND task_type = 'briefing_refresh' AND status = 'processing'",
        )
        .bind(prepared.task_id)
        .execute(&mut **transaction)
        .await?;
    }
    let delay = next_sweep_delay(transaction, prepared.user_id, config).await?;
    let has_non_roundup_writes = !publication.append_segments.is_empty()
        || !publication.compactions.is_empty()
        || prepared.mode == BriefingRefreshMode::Full;
    Ok(BriefingRefreshApplyOutcome {
        version,
        appended_segments: appended,
        compacted_segments: compacted,
        recomposed_cards: recomposed,
        retired_segments: retired + idle_retired,
        stale: (has_non_roundup_writes && (version_stale || !append_current)) || roundup_stale,
        next_sweep_delay_seconds: delay,
    })
}

async fn full_publication_preserves_coverage(
    transaction: &mut Transaction<'static, Postgres>,
    user_id: i64,
    composed: &[ComposedBriefingAppend],
) -> Result<bool, sqlx::Error> {
    let old = sqlx::query_scalar::<_, Value>(
        "SELECT source_keys::jsonb FROM briefing_segments
         WHERE user_id=$1::bigint AND segment_kind <> 'story_group' AND status IN ('active','degraded') FOR UPDATE",
    )
    .bind(user_id)
    .fetch_all(&mut **transaction)
    .await?;
    let old_keys = old.iter().flat_map(json_strings).collect::<Vec<_>>();
    let eligible = load_eligible_sources_for_keys(transaction, user_id, &old_keys).await?;
    let replacement = composed
        .iter()
        .flat_map(|append| &append.segment.source_keys)
        .collect::<HashSet<_>>();
    Ok(eligible.keys().all(|key| replacement.contains(key)))
}

pub(super) async fn append_publication_is_current(
    transaction: &mut Transaction<'static, Postgres>,
    user_id: i64,
    composed: &[ComposedBriefingAppend],
) -> Result<bool, BriefingRefreshRepositoryError> {
    let expected = composed
        .iter()
        .flat_map(|window| window.pending_rows.iter())
        .map(|row| {
            (
                row.id,
                (row.source_kind.clone(), row.source_id, row.lens_key.clone()),
            )
        })
        .collect::<BTreeMap<_, _>>();
    if expected.is_empty() {
        return Ok(true);
    }
    let ids = expected.keys().copied().collect::<Vec<_>>();
    let news_ids = expected
        .values()
        .filter(|(kind, _, _)| kind == "news")
        .map(|(_, id, _)| *id)
        .collect::<Vec<_>>();
    sqlx::query("SELECT id FROM news_items WHERE id=ANY($1::bigint[]) ORDER BY id FOR SHARE")
        .bind(news_ids)
        .execute(&mut **transaction)
        .await?;
    let stale:bool=sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM briefing_pending_sources p WHERE p.user_id=$1::bigint AND p.id=ANY($2::bigint[]) AND p.source_kind='news' AND NOT COALESCE(news_filter_pending_admits($1,p.source_id,p.filter_revision,p.filter_input_hash,p.filter_outcome),false))")
        .bind(user_id).bind(&ids).fetch_one(&mut **transaction).await?;
    if stale {
        return Ok(false);
    }
    let actual = sqlx::query_as::<_, (i64, String, i64, String)>(
        r#"
        SELECT id::bigint, source_kind, source_id::bigint, lens_key
        FROM briefing_pending_sources
        WHERE user_id = $1::bigint AND id = ANY($2::bigint[])
        FOR UPDATE
        "#,
    )
    .bind(user_id)
    .bind(&ids)
    .fetch_all(&mut **transaction)
    .await?
    .into_iter()
    .map(|(id, kind, source_id, lens)| (id, (kind, source_id, lens)))
    .collect::<BTreeMap<_, _>>();
    if actual != expected {
        return Ok(false);
    }
    let source_keys = composed
        .iter()
        .flat_map(|window| window.segment.source_keys.iter().cloned())
        .collect::<Vec<_>>();
    let eligible = load_eligible_sources_for_keys(transaction, user_id, &source_keys).await?;
    Ok(eligible.len() == source_keys.iter().collect::<HashSet<_>>().len())
}

pub(super) async fn compaction_is_current(
    transaction: &mut Transaction<'static, Postgres>,
    user_id: i64,
    plan: &ComposedBriefingCompaction,
) -> Result<bool, BriefingRefreshRepositoryError> {
    let expected = plan
        .donors
        .iter()
        .map(|donor| (donor.segment_id, donor.source_keys.clone()))
        .collect::<BTreeMap<_, _>>();
    let ids = expected.keys().copied().collect::<Vec<_>>();
    let actual = sqlx::query_as::<_, (i64, Value)>(
        r#"
        SELECT id::bigint, source_keys::jsonb
        FROM briefing_segments
        WHERE user_id = $1::bigint AND id = ANY($2::bigint[])
          AND status IN ('active', 'degraded')
        FOR UPDATE
        "#,
    )
    .bind(user_id)
    .bind(&ids)
    .fetch_all(&mut **transaction)
    .await?
    .into_iter()
    .map(|(id, keys)| (id, json_strings(&keys)))
    .collect::<BTreeMap<_, _>>();
    if actual != expected {
        return Ok(false);
    }
    let all = expected
        .values()
        .flat_map(|keys| keys.iter().cloned())
        .collect::<Vec<_>>();
    let eligible = load_eligible_sources_for_keys(transaction, user_id, &all).await?;
    let current = all
        .into_iter()
        .filter(|key| eligible.contains_key(key))
        .collect::<BTreeSet<_>>();
    Ok(current
        == plan
            .planned_source_keys
            .iter()
            .cloned()
            .collect::<BTreeSet<_>>())
}

async fn recompose_card(
    transaction: &mut Transaction<'static, Postgres>,
    plan: &ComposedBriefingCompaction,
) -> Result<(), BriefingRefreshRepositoryError> {
    let ([donor], [segment]) = (plan.donors.as_slice(), plan.segments.as_slice()) else {
        return Err(BriefingRefreshRepositoryError::InvalidCardRecomposition);
    };
    if donor.source_keys != segment.source_keys {
        return Err(BriefingRefreshRepositoryError::InvalidCardRecomposition);
    }
    // `compaction_is_current` already fenced this row. Keep both the timestamp and
    // segment ID, the lens's secondary sort key, so tied cards retain their order.
    sqlx::query(
        r#"
        UPDATE briefing_segments
        SET blocks = $2, markdown_raw = $3, narration_text = $4, event_groups = $5,
            model = $6, prompt_version = $7, interest_score = $8, status = 'active', warnings = '[]'::jsonb,
            input_tokens = NULL, output_tokens = NULL, generation_ms = NULL,
            updated_at = timezone('UTC', clock_timestamp())
        WHERE id = $1::bigint
        "#,
    )
    .bind(donor.segment_id)
    .bind(&segment.blocks)
    .bind(&segment.markdown_raw)
    .bind(&segment.narration_text)
    .bind(json!(segment.event_groups))
    .bind(&segment.model)
    .bind(&segment.prompt_version)
    .bind(segment.interest_score)
    .execute(&mut **transaction)
    .await?;
    Ok(())
}

pub(super) async fn persist_segment(
    transaction: &mut Transaction<'static, Postgres>,
    prepared: &PreparedBriefingRefresh,
    segment: &ComposedBriefingSegment,
) -> Result<(), BriefingRefreshRepositoryError> {
    sqlx::query(
        r#"
        INSERT INTO briefing_segments (
            lens_id, user_id, segment_kind, blocks, markdown_raw, narration_text, source_keys,
            event_groups, status, model, prompt_version, interest_score, warnings, created_at, updated_at
        )
        VALUES (
            $1::bigint::integer, $2::bigint::integer, 'card', $3, $4, $5, $6, $7,
            'active', $8, $9, $10, '[]'::jsonb,
            timezone('UTC', clock_timestamp()), timezone('UTC', clock_timestamp())
        )
        "#,
    )
    .bind(segment.lens.id)
    .bind(prepared.user_id)
    .bind(&segment.blocks)
    .bind(&segment.markdown_raw)
    .bind(&segment.narration_text)
    .bind(json!(segment.source_keys))
    .bind(json!(segment.event_groups))
    .bind(&segment.model)
    .bind(&segment.prompt_version)
    .bind(segment.interest_score)
    .execute(&mut **transaction)
    .await?;
    Ok(())
}

async fn persist_news_roundup(
    transaction: &mut Transaction<'static, Postgres>,
    prepared: &PreparedBriefingRefresh,
    roundup: &ComposedNewsRoundup,
) -> Result<(), BriefingRefreshRepositoryError> {
    sqlx::query(
        r#"
        INSERT INTO briefing_news_roundups (
            lens_id, user_id, story_segment_ids, blocks, markdown_raw, narration_text,
            source_keys, event_groups, status, model, prompt_version, warnings,
            created_at, updated_at
        )
        VALUES (
            $1::bigint::integer, $2::bigint::integer, $3, $4, $5, $6,
            $7, $8, 'active', $9, $10, '[]'::jsonb,
            timezone('UTC', clock_timestamp()), timezone('UTC', clock_timestamp())
        )
        "#,
    )
    .bind(roundup.segment.lens.id)
    .bind(prepared.user_id)
    .bind(&roundup.story_segment_ids)
    .bind(&roundup.segment.blocks)
    .bind(&roundup.segment.markdown_raw)
    .bind(&roundup.segment.narration_text)
    .bind(json!(roundup.segment.source_keys))
    .bind(json!(roundup.segment.event_groups))
    .bind(&roundup.segment.model)
    .bind(&roundup.segment.prompt_version)
    .execute(&mut **transaction)
    .await?;
    Ok(())
}

async fn roundups_are_fenced(
    transaction: &mut Transaction<'static, Postgres>,
    user_id: i64,
    roundups: &[ComposedNewsRoundup],
    allow_existing_roundup: bool,
) -> Result<bool, BriefingRefreshRepositoryError> {
    let mut story_ids = BTreeSet::new();
    let mut source_keys = Vec::new();
    for roundup in roundups {
        if roundup.story_segment_ids.is_empty() {
            return Ok(false);
        }
        story_ids.extend(roundup.story_segment_ids.iter().copied());
        source_keys.extend(roundup.segment.source_keys.iter().cloned());
    }
    let ids = story_ids.into_iter().collect::<Vec<_>>();
    let active_rows = sqlx::query_as::<_, (i64, Value)>(
        r#"
        SELECT id::bigint, source_keys::jsonb
        FROM briefing_segments
        WHERE user_id = $1::bigint
          AND id = ANY($2::bigint[])
          AND segment_kind = 'story_group'
          AND status IN ('active', 'degraded')
        ORDER BY id
        FOR UPDATE
        "#,
    )
    .bind(user_id)
    .bind(&ids)
    .fetch_all(&mut **transaction)
    .await?;
    if active_rows.len() != ids.len() {
        return Ok(false);
    }
    let active_by_id = active_rows
        .into_iter()
        .map(|(id, keys)| (id, json_strings(&keys).into_iter().collect::<BTreeSet<_>>()))
        .collect::<BTreeMap<_, _>>();
    for roundup in roundups {
        let mut expected_keys = BTreeSet::new();
        for id in &roundup.story_segment_ids {
            let Some(keys) = active_by_id.get(id) else {
                return Ok(false);
            };
            expected_keys.extend(keys.iter().cloned());
        }
        let actual_keys = roundup
            .segment
            .source_keys
            .iter()
            .cloned()
            .collect::<BTreeSet<_>>();
        if actual_keys != expected_keys {
            return Ok(false);
        }
    }
    if !allow_existing_roundup {
        let already_covered: bool = sqlx::query_scalar(
            r#"
            SELECT EXISTS (
                SELECT 1 FROM briefing_news_roundups
                WHERE user_id = $1::bigint
                  AND status IN ('active', 'degraded')
                  AND story_segment_ids && $2::bigint[]
            )
            "#,
        )
        .bind(user_id)
        .bind(&ids)
        .fetch_one(&mut **transaction)
        .await?;
        if already_covered {
            return Ok(false);
        }
    }
    let eligible = load_eligible_sources_for_keys(transaction, user_id, &source_keys).await?;
    Ok(eligible.len() == source_keys.iter().collect::<HashSet<_>>().len())
}

async fn full_roundups_preserve_coverage(
    transaction: &mut Transaction<'static, Postgres>,
    user_id: i64,
    roundups: &[ComposedNewsRoundup],
) -> Result<bool, sqlx::Error> {
    let old = sqlx::query_scalar::<_, Value>(
        "SELECT source_keys::jsonb FROM briefing_news_roundups WHERE user_id = $1::bigint AND status IN ('active', 'degraded') FOR UPDATE",
    )
    .bind(user_id)
    .fetch_all(&mut **transaction)
    .await?;
    let old_keys = old.iter().flat_map(json_strings).collect::<Vec<_>>();
    let eligible = load_eligible_sources_for_keys(transaction, user_id, &old_keys).await?;
    let replacement = roundups
        .iter()
        .flat_map(|roundup| &roundup.segment.source_keys)
        .collect::<HashSet<_>>();
    Ok(eligible.keys().all(|key| replacement.contains(key)))
}

async fn roundup_compaction_is_current(
    transaction: &mut Transaction<'static, Postgres>,
    user_id: i64,
    plan: &ComposedNewsRoundupCompaction,
) -> Result<bool, BriefingRefreshRepositoryError> {
    if plan.donor_roundup_ids.is_empty() {
        return Ok(false);
    }
    let active_donors = sqlx::query_scalar::<_, i64>(
        r#"
        SELECT id::bigint
        FROM briefing_news_roundups
        WHERE user_id = $1::bigint
          AND id = ANY($2::bigint[])
          AND status IN ('active', 'degraded')
        ORDER BY id
        FOR UPDATE
        "#,
    )
    .bind(user_id)
    .bind(&plan.donor_roundup_ids)
    .fetch_all(&mut **transaction)
    .await?;
    let expected_donors = plan
        .donor_roundup_ids
        .iter()
        .copied()
        .collect::<BTreeSet<_>>();
    if active_donors.into_iter().collect::<BTreeSet<_>>() != expected_donors {
        return Ok(false);
    }
    if plan.roundups.is_empty() {
        return Ok(plan.story_segment_ids.is_empty());
    }
    roundups_are_fenced(transaction, user_id, &plan.roundups, true).await
}

pub(super) async fn persist_embedding_usage(
    transaction: &mut Transaction<'static, Postgres>,
    publication: &BriefingRefreshPublication,
) -> Result<(), sqlx::Error> {
    persist_embedding_usage_records(
        transaction,
        publication.prepared.task_id,
        publication.prepared.user_id,
        &publication.embedding_usage,
    )
    .await
}

pub(super) async fn persist_embedding_usage_records(
    transaction: &mut Transaction<'_, Postgres>,
    task_id: i64,
    user_id: i64,
    embedding_usage: &[BriefingEmbeddingUsage],
) -> Result<(), sqlx::Error> {
    for usage in embedding_usage {
        let total = usage
            .usage
            .input_tokens
            .saturating_add(usage.usage.output_tokens);
        sqlx::query(
            r#"
            INSERT INTO vendor_usage_records (
                provider, model, feature, operation, source, request_id, task_id, user_id,
                request_count, input_tokens, output_tokens, total_tokens,
                currency, metadata, created_at
            )
            VALUES (
                $1, $2, 'briefing_event_grouping', 'briefing.embed_events', 'queue', $3,
                $4::bigint::integer, $5::bigint::integer, $6, $7, $8, $9,
                'USD', '{}'::jsonb, timezone('UTC', clock_timestamp())
            )
            "#,
        )
        .bind(&usage.provider)
        .bind(&usage.model)
        .bind(&usage.provider_response_id)
        .bind(task_id)
        .bind(user_id)
        .bind(u64_to_i32(usage.usage.request_count))
        .bind(u64_to_i32(usage.usage.input_tokens))
        .bind(u64_to_i32(usage.usage.output_tokens))
        .bind(u64_to_i32(total))
        .execute(&mut **transaction)
        .await?;
    }
    Ok(())
}

pub(super) async fn retire_read_segments(
    transaction: &mut Transaction<'static, Postgres>,
    user_id: i64,
) -> Result<usize, BriefingRefreshRepositoryError> {
    let segments = sqlx::query_as::<_, (i64, Value)>(
        "SELECT id::bigint, source_keys::jsonb FROM briefing_segments WHERE user_id = $1::bigint AND status IN ('active', 'degraded') FOR UPDATE",
    )
    .bind(user_id)
    .fetch_all(&mut **transaction)
    .await?;
    let roundups = sqlx::query_as::<_, (i64, Value)>(
        "SELECT id::bigint, source_keys::jsonb FROM briefing_news_roundups WHERE user_id = $1::bigint AND status IN ('active', 'degraded') FOR UPDATE",
    )
    .bind(user_id)
    .fetch_all(&mut **transaction)
    .await?;
    let all_keys = segments
        .iter()
        .chain(roundups.iter())
        .flat_map(|(_, keys)| json_strings(keys))
        .collect::<Vec<_>>();
    let read = crate::briefing::read_source_keys(transaction, user_id, &all_keys).await?;
    let seg_ids = segments
        .into_iter()
        .filter_map(|(id, keys)| {
            let keys = json_strings(&keys);
            (!keys.is_empty() && keys.iter().all(|key| read.contains(key))).then_some(id)
        })
        .collect::<Vec<_>>();
    let roundup_ids = roundups
        .into_iter()
        .filter_map(|(id, keys)| {
            let keys = json_strings(&keys);
            (!keys.is_empty() && keys.iter().all(|key| read.contains(key))).then_some(id)
        })
        .collect::<Vec<_>>();
    let mut retired = 0_usize;
    if !seg_ids.is_empty() {
        retired += sqlx::query(
            "UPDATE briefing_segments SET status = 'retired', updated_at = timezone('UTC', clock_timestamp()) WHERE id = ANY($1::bigint[])",
        )
        .bind(&seg_ids)
        .execute(&mut **transaction)
        .await?
        .rows_affected() as usize;
    }
    if !roundup_ids.is_empty() {
        retired += sqlx::query(
            "UPDATE briefing_news_roundups SET status = 'retired', updated_at = timezone('UTC', clock_timestamp()) WHERE id = ANY($1::bigint[])",
        )
        .bind(&roundup_ids)
        .execute(&mut **transaction)
        .await?
        .rows_affected() as usize;
    }
    Ok(retired)
}

pub(super) async fn retire_idle_lenses(
    transaction: &mut Transaction<'static, Postgres>,
    user_id: i64,
    config: &BriefingRefreshConfig,
) -> Result<usize, sqlx::Error> {
    Ok(sqlx::query(
        r#"
        UPDATE briefing_lenses AS lens
        SET status = 'retired', retired_at = timezone('UTC', clock_timestamp()),
            updated_at = timezone('UTC', clock_timestamp())
        WHERE lens.user_id = $1::bigint AND lens.status = 'active'
          AND lens.key NOT IN ('podcasts', 'articles')
          AND (NOT lens.accepts_news OR lens.updated_at < timezone('UTC', clock_timestamp()) - ($2::text || ' days')::interval)
          AND NOT EXISTS (
              SELECT 1 FROM briefing_segments AS segment
              WHERE segment.lens_id = lens.id AND segment.status IN ('active', 'degraded')
          )
          AND NOT EXISTS (
              SELECT 1 FROM briefing_news_roundups AS roundup
              WHERE roundup.lens_id = lens.id AND roundup.status IN ('active', 'degraded')
          )
          AND NOT EXISTS (
              SELECT 1 FROM briefing_pending_sources AS pending
              WHERE pending.user_id = lens.user_id AND pending.lens_key = lens.key
          )
        "#,
    )
    .bind(user_id)
    .bind(i32::try_from(config.lens_idle_days).unwrap_or(i32::MAX))
    .execute(&mut **transaction)
    .await?
    .rows_affected() as usize)
}

pub(super) async fn masthead_deck(
    transaction: &mut Transaction<'static, Postgres>,
    user_id: i64,
) -> Result<String, sqlx::Error> {
    let titles = sqlx::query_scalar::<_, String>(
        "SELECT title FROM briefing_lenses WHERE user_id = $1::bigint AND status = 'active' ORDER BY position LIMIT 4",
    )
    .bind(user_id)
    .fetch_all(&mut **transaction)
    .await?;
    Ok(if titles.is_empty() {
        DEFAULT_MASTHEAD_DECK.to_owned()
    } else {
        format!(
            "New unread segments are ready across {}.",
            titles.join(", ")
        )
    })
}

pub(super) async fn next_sweep_delay(
    transaction: &mut Transaction<'static, Postgres>,
    user_id: i64,
    config: &BriefingRefreshConfig,
) -> Result<i64, sqlx::Error> {
    let deadline = sqlx::query_scalar::<_, Option<NaiveDateTime>>(
        r#"
        WITH pending_by_lens AS (
            SELECT CASE WHEN pending.lens_key IS NULL THEN $5::bigint ELSE $2::bigint END AS minimum_count,
                   CASE WHEN pending.lens_key IS NULL THEN $3::bigint ELSE $4::bigint END AS max_age_seconds,
                   count(*)::bigint AS source_count,
                   min(pending.enqueued_at) AS oldest_at
            FROM briefing_pending_sources AS pending
            LEFT JOIN briefing_lenses AS lens
              ON lens.user_id = pending.user_id AND lens.key = pending.lens_key
            WHERE pending.user_id = $1::bigint AND pending.source_kind = 'news'
              AND (
                  pending.lens_key IS NULL
                  OR (lens.status = 'active' AND lens.tier = 'news')
              )
            GROUP BY pending.lens_key
        ), uncomposed_by_lens AS (
            SELECT segment.lens_id,
                   count(*)::bigint AS group_count,
                   min(segment.created_at) AS oldest_at
            FROM briefing_segments AS segment
            JOIN briefing_lenses AS lens ON lens.id = segment.lens_id
            WHERE segment.user_id = $1::bigint
              AND segment.segment_kind = 'story_group'
              AND segment.status IN ('active', 'degraded')
              AND lens.status = 'active' AND lens.tier = 'news'
              AND NOT EXISTS (
                  SELECT 1 FROM briefing_news_roundups AS roundup
                  WHERE roundup.user_id = $1::bigint
                    AND roundup.status IN ('active', 'degraded')
                    AND roundup.story_segment_ids @> ARRAY[segment.id::bigint]
              )
            GROUP BY segment.lens_id
        ), deadlines AS (
            SELECT CASE WHEN source_count >= minimum_count
                        THEN timezone('UTC', clock_timestamp())
                        ELSE oldest_at + make_interval(secs => max_age_seconds)
                   END AS due_at
            FROM pending_by_lens
            UNION ALL
            SELECT CASE WHEN group_count >= $2
                        THEN timezone('UTC', clock_timestamp())
                        ELSE oldest_at + make_interval(secs => $3::bigint)
                   END AS due_at
            FROM uncomposed_by_lens
        )
        SELECT min(due_at)
        FROM deadlines
        "#,
    )
    .bind(user_id)
    .bind(i64::try_from(config.window_min).unwrap_or(i64::MAX))
    .bind(config.pending_max_age_seconds)
    .bind(config.story_group_coalesce_seconds)
    .bind(i64::try_from(config.new_lens_min_items).unwrap_or(i64::MAX))
    .fetch_one(&mut **transaction)
    .await?;
    let pending_delay = deadline.map(|deadline| {
        // Zero signals overdue work to the worker's no-progress backoff.
        let remaining = deadline - Utc::now().naive_utc();
        remaining.num_seconds().max(0) + i64::from(remaining.subsec_nanos() > 0)
    });
    Ok(pending_delay.map_or(config.sweep_seconds, |delay| {
        config.sweep_seconds.min(delay)
    }))
}

pub(super) async fn bump_first_edition_revision(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        r#"
        UPDATE onboarding_first_edition_runs
        SET revision = revision + 1
        WHERE user_id = $1::bigint AND status = 'active'
        "#,
    )
    .bind(user_id)
    .execute(&mut **transaction)
    .await?;
    Ok(())
}
