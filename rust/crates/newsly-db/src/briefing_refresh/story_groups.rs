//! Stage 1 News story-group publication and Stage 2 prose-roundup batch preparation.

use super::{
    BRIEFING_STORY_GROUP_MERGE_WINDOW_SECONDS, BRIEFING_STORY_GROUP_PROMPT_VERSION, BTreeMap,
    BTreeSet, BriefingEmbeddingUsage, BriefingExistingStoryGroup, BriefingNewsGroupBatch,
    BriefingNewsRoundupBatch, BriefingNewsRoundupCompactionBatch, BriefingPendingIdentity,
    BriefingRefreshClaimFence, BriefingRefreshConfig, BriefingRefreshLens, BriefingRefreshMode,
    BriefingRefreshRepositoryError, BriefingRefreshSource, BriefingStoryGroupRef, FromRow, HashMap,
    HashSet, NaiveDateTime, PlannedNewsStoryGroup, Postgres, PreparedBriefingRefresh,
    PublishBriefingStoryGroupsOutcome, Transaction, Utc, Value, json,
    preparation::{active_lenses, lock_state, pending_news_rows},
    publication::{bump_first_edition_revision, persist_embedding_usage_records},
    sources::{event_group_count, json_strings, load_eligible_sources_for_keys, source_from_news},
};

const MAX_EXISTING_STORY_GROUPS_PER_LENS: i64 = 256;

pub(super) async fn load_news_group_batches(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
    mode: BriefingRefreshMode,
    config: &BriefingRefreshConfig,
) -> Result<Vec<BriefingNewsGroupBatch>, BriefingRefreshRepositoryError> {
    let lenses = active_lenses(transaction, user_id).await?;
    let news_rows =
        pending_news_rows(transaction, user_id, mode == BriefingRefreshMode::Full).await?;
    let mut rows_by_lens: HashMap<
        String,
        Vec<(
            BriefingPendingIdentity,
            BriefingRefreshSource,
            NaiveDateTime,
        )>,
    > = HashMap::new();
    for row in news_rows {
        rows_by_lens.entry(row.lens_key.clone()).or_default().push((
            BriefingPendingIdentity {
                id: row.pending_id,
                source_kind: "news".to_owned(),
                source_id: row.source.id,
                lens_key: row.lens_key.clone(),
            },
            source_from_news(&row.source),
            row.enqueued_at,
        ));
    }
    let now = Utc::now().naive_utc();
    let mut ready_batches = Vec::new();
    let mut ready_lens_ids = Vec::new();
    for lens in lenses {
        if lens.tier != "news" {
            continue;
        }
        let Some(rows) = rows_by_lens.remove(&lens.key) else {
            continue;
        };
        let ready = mode == BriefingRefreshMode::Full
            || rows.len() >= config.window_min
            || rows.first().is_some_and(|row| {
                (now - row.2).num_seconds() >= config.story_group_coalesce_seconds
            });
        if !ready {
            continue;
        }
        let (pending_rows, sources): (Vec<_>, Vec<_>) = rows
            .into_iter()
            .map(|(pending, source, _)| (pending, source))
            .unzip();
        ready_lens_ids.push(lens.id);
        ready_batches.push((lens, pending_rows, sources));
    }
    let mut existing_by_lens = if mode == BriefingRefreshMode::Full || ready_lens_ids.is_empty() {
        HashMap::new()
    } else {
        load_recent_story_groups_by_lens(transaction, user_id, &ready_lens_ids).await?
    };
    let batches = ready_batches
        .into_iter()
        .map(|(lens, pending_rows, sources)| {
            let existing_story_groups = existing_by_lens.remove(&lens.id).unwrap_or_default();
            BriefingNewsGroupBatch {
                lens,
                pending_rows,
                sources,
                existing_story_groups,
            }
        })
        .collect();
    Ok(batches)
}

async fn load_recent_story_groups_by_lens(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
    lens_ids: &[i64],
) -> Result<HashMap<i64, Vec<BriefingExistingStoryGroup>>, sqlx::Error> {
    let rows = sqlx::query_as::<_, (i64, i64, Value)>(
        r#"
        SELECT id::bigint, lens_id::bigint, source_keys::jsonb
        FROM (
            SELECT id, lens_id, source_keys, created_at,
                   ROW_NUMBER() OVER (PARTITION BY lens_id ORDER BY created_at DESC, id DESC) AS rn
            FROM briefing_segments
            WHERE user_id = $1::bigint
              AND lens_id = ANY($2::bigint[])
              AND segment_kind = 'story_group'
              AND status IN ('active', 'degraded')
              AND created_at >= timezone('UTC', clock_timestamp()) - make_interval(secs => $3::bigint::double precision)
        ) AS recent
        WHERE rn <= $4::bigint
        ORDER BY lens_id ASC, created_at ASC, id ASC
        "#,
    )
    .bind(user_id)
    .bind(lens_ids)
    .bind(BRIEFING_STORY_GROUP_MERGE_WINDOW_SECONDS)
    .bind(MAX_EXISTING_STORY_GROUPS_PER_LENS)
    .fetch_all(&mut **transaction)
    .await?;
    if rows.is_empty() {
        return Ok(HashMap::new());
    }
    let all_keys = rows
        .iter()
        .flat_map(|(_, _, raw_keys)| json_strings(raw_keys))
        .collect::<BTreeSet<_>>()
        .into_iter()
        .collect::<Vec<_>>();
    let eligible = load_eligible_sources_for_keys(transaction, user_id, &all_keys).await?;
    let mut by_lens: HashMap<i64, Vec<BriefingExistingStoryGroup>> = HashMap::new();
    for (segment_id, lens_id, raw_keys) in rows {
        let sources: Vec<BriefingRefreshSource> = json_strings(&raw_keys)
            .into_iter()
            .filter_map(|key| eligible.get(&key).cloned())
            .collect();
        if sources.is_empty() {
            continue;
        }
        by_lens
            .entry(lens_id)
            .or_default()
            .push(BriefingExistingStoryGroup {
                segment_id,
                sources,
            });
    }
    Ok(by_lens)
}

#[derive(Debug, FromRow)]
struct StoryGroupSegmentRow {
    id: i64,
    lens_id: i64,
    source_keys: Value,
    created_at: NaiveDateTime,
}

#[derive(Debug, Clone, FromRow)]
struct RoundupRow {
    id: i64,
    lens_id: i64,
    lens_key: String,
    lens_tier: String,
    lens_title: String,
    lens_deck: String,
    lens_position: i32,
    story_segment_ids: Vec<i64>,
    source_keys: Value,
    event_groups: Option<Value>,
}

/// Publish Stage 1 clustered News story groups into `briefing_segments` under the exact
/// refresh claim fence, repair any stale active story groups deterministically, and load
/// the Stage 2 prose-roundup batches for the same refresh.
pub async fn publish_briefing_story_groups(
    transaction: &mut Transaction<'_, Postgres>,
    prepared: &PreparedBriefingRefresh,
    claim_fence: &BriefingRefreshClaimFence,
    planned_groups: &[PlannedNewsStoryGroup],
    embedding_usage: &[BriefingEmbeddingUsage],
    config: &BriefingRefreshConfig,
) -> Result<PublishBriefingStoryGroupsOutcome, BriefingRefreshRepositoryError> {
    config.validate()?;
    if !crate::news_filter::lock_active_user(transaction, prepared.user_id).await? {
        return Ok(PublishBriefingStoryGroupsOutcome::Stale);
    }
    if !live_claim_is_fenced(transaction, prepared.task_id, prepared.user_id, claim_fence).await? {
        return Ok(PublishBriefingStoryGroupsOutcome::Stale);
    }
    let current_version = lock_state(transaction, prepared.user_id).await?;
    if !planned_groups.is_empty()
        && !story_group_pending_is_current(transaction, prepared.user_id, planned_groups).await?
    {
        return Ok(PublishBriefingStoryGroupsOutcome::Stale);
    }

    let mut published_groups = 0_usize;
    let mut compacted_old_groups = 0_usize;
    if prepared.mode == BriefingRefreshMode::Full && !planned_groups.is_empty() {
        if !full_story_groups_preserve_coverage(transaction, prepared.user_id, planned_groups)
            .await?
        {
            return Ok(PublishBriefingStoryGroupsOutcome::Stale);
        }
        compacted_old_groups = sqlx::query(
            r#"
            UPDATE briefing_segments
            SET status = 'compacted', updated_at = timezone('UTC', clock_timestamp())
            WHERE user_id = $1::bigint
              AND segment_kind = 'story_group'
              AND status IN ('active', 'degraded')
            "#,
        )
        .bind(prepared.user_id)
        .execute(&mut **transaction)
        .await?
        .rows_affected() as usize;
    }

    for group in planned_groups {
        let merged = if prepared.mode != BriefingRefreshMode::Full
            && let Some(target_segment_id) = group.merge_target_segment_id
        {
            merge_into_active_story_group(transaction, prepared.user_id, target_segment_id, group)
                .await?
        } else {
            false
        };
        if !merged {
            let (insert_keys, insert_narration) = if group.merge_target_segment_id.is_some() {
                // Target segment was concurrently retired or lost eligibility; publish only the
                // new pending sources as a fresh group so read stories are never revived.
                let pending_keys = pending_source_keys_in_order(group);
                let eligible =
                    load_eligible_sources_for_keys(transaction, prepared.user_id, &pending_keys)
                        .await?;
                let narration = build_story_group_narration(&pending_keys, &eligible);
                (pending_keys, narration)
            } else {
                (group.source_keys.clone(), group.narration_text.clone())
            };
            sqlx::query(
                r#"
                INSERT INTO briefing_segments (
                    lens_id, user_id, segment_kind, blocks, markdown_raw, narration_text,
                    source_keys, event_groups, status, model, prompt_version, warnings,
                    created_at, updated_at
                )
                VALUES (
                    $1::bigint::integer, $2::bigint::integer, 'story_group', '[]'::jsonb, '',
                    $3, $4, $5, 'active', 'deterministic', $6, '[]'::jsonb,
                    timezone('UTC', clock_timestamp()), timezone('UTC', clock_timestamp())
                )
                "#,
            )
            .bind(group.lens.id)
            .bind(prepared.user_id)
            .bind(&insert_narration)
            .bind(json!(&insert_keys))
            .bind(json!([&insert_keys]))
            .bind(BRIEFING_STORY_GROUP_PROMPT_VERSION)
            .execute(&mut **transaction)
            .await?;
        }

        let pending_ids = group
            .pending_rows
            .iter()
            .map(|row| row.id)
            .collect::<Vec<_>>();
        let deleted = sqlx::query(
            "DELETE FROM briefing_pending_sources WHERE user_id = $1::bigint AND id = ANY($2::bigint[])",
        )
        .bind(prepared.user_id)
        .bind(&pending_ids)
        .execute(&mut **transaction)
        .await?
        .rows_affected() as usize;
        if deleted != pending_ids.len() {
            return Err(BriefingRefreshRepositoryError::PendingOwnershipLost);
        }
        published_groups += 1;
    }

    let repaired_groups = if prepared.mode == BriefingRefreshMode::Full {
        0
    } else {
        repair_story_groups(transaction, prepared.user_id).await?
    };

    persist_embedding_usage_records(
        transaction,
        prepared.task_id,
        prepared.user_id,
        embedding_usage,
    )
    .await?;

    let state_changed = published_groups > 0 || repaired_groups > 0 || compacted_old_groups > 0;
    let next_version = if state_changed {
        let next = current_version.saturating_add(1);
        sqlx::query("UPDATE briefing_states SET version = $2 WHERE user_id = $1::bigint")
            .bind(prepared.user_id)
            .bind(next)
            .execute(&mut **transaction)
            .await?;
        bump_first_edition_revision(transaction, prepared.user_id).await?;
        next
    } else {
        current_version
    };

    let news_roundup_batches =
        load_news_roundup_batches(transaction, prepared.user_id, prepared.mode, config).await?;
    let news_roundup_compactions = if prepared.mode == BriefingRefreshMode::Full {
        Vec::new()
    } else {
        load_news_roundup_compactions(transaction, prepared.user_id).await?
    };

    let mut updated = prepared.clone();
    updated.starting_version = next_version;
    updated.prepared_state_changed = prepared.prepared_state_changed || state_changed;
    updated.news_group_batches.clear();
    updated.news_roundup_batches = news_roundup_batches;
    updated.news_roundup_compactions = news_roundup_compactions;

    Ok(PublishBriefingStoryGroupsOutcome::Ready {
        prepared: updated,
        published_groups,
        repaired_groups,
    })
}

async fn live_claim_is_fenced(
    transaction: &mut Transaction<'_, Postgres>,
    task_id: i64,
    user_id: i64,
    claim_fence: &BriefingRefreshClaimFence,
) -> Result<bool, sqlx::Error> {
    Ok(sqlx::query_scalar::<_, i64>(
        r#"
        SELECT id::bigint FROM processing_tasks
        WHERE id = $1::bigint AND task_type = 'briefing_refresh'
          AND owner_user_id = $2::bigint AND status = 'processing'
          AND locked_by = $3 AND lease_token = $4
          AND retry_count = $5 AND executor_runtime = $6
          AND executor_version = $7 AND executor_namespace = $8
          AND lease_expires_at > timezone('UTC', clock_timestamp())
        FOR SHARE
        "#,
    )
    .bind(task_id)
    .bind(user_id)
    .bind(&claim_fence.locked_by)
    .bind(claim_fence.lease_token)
    .bind(claim_fence.retry_count)
    .bind(&claim_fence.executor_runtime)
    .bind(claim_fence.executor_version)
    .bind(&claim_fence.executor_namespace)
    .fetch_optional(&mut **transaction)
    .await?
    .is_some())
}

async fn story_group_pending_is_current(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
    groups: &[PlannedNewsStoryGroup],
) -> Result<bool, BriefingRefreshRepositoryError> {
    let expected = groups
        .iter()
        .flat_map(|group| group.pending_rows.iter())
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
    let news_ids = expected.values().map(|(_, id, _)| *id).collect::<Vec<_>>();
    sqlx::query("SELECT id FROM news_items WHERE id = ANY($1::bigint[]) ORDER BY id FOR SHARE")
        .bind(&news_ids)
        .execute(&mut **transaction)
        .await?;
    let filter_stale: bool = sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM briefing_pending_sources p WHERE p.user_id = $1::bigint AND p.id = ANY($2::bigint[]) AND p.source_kind = 'news' AND NOT COALESCE(news_filter_pending_admits($1, p.source_id, p.filter_revision, p.filter_input_hash, p.filter_outcome), false))",
    )
    .bind(user_id)
    .bind(&ids)
    .fetch_one(&mut **transaction)
    .await?;
    if filter_stale {
        return Ok(false);
    }
    let actual = sqlx::query_as::<_, (i64, String, i64, String)>(
        r#"
        SELECT id::bigint, source_kind, source_id::bigint, lens_key
        FROM briefing_pending_sources
        WHERE user_id = $1::bigint AND id = ANY($2::bigint[])
          AND lens_key IS NOT NULL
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
    let pending_source_keys = groups
        .iter()
        .flat_map(|group| {
            group
                .pending_rows
                .iter()
                .map(|row| format!("{}:{}", row.source_kind, row.source_id))
        })
        .collect::<BTreeSet<_>>()
        .into_iter()
        .collect::<Vec<_>>();
    let eligible =
        load_eligible_sources_for_keys(transaction, user_id, &pending_source_keys).await?;
    Ok(eligible.len() == pending_source_keys.len())
}

fn pending_source_keys_in_order(group: &PlannedNewsStoryGroup) -> Vec<String> {
    let pending_set: HashSet<String> = group
        .pending_rows
        .iter()
        .map(|row| format!("{}:{}", row.source_kind, row.source_id))
        .collect();
    let mut ordered = Vec::with_capacity(pending_set.len());
    let mut seen = HashSet::with_capacity(pending_set.len());
    for key in &group.source_keys {
        if pending_set.contains(key) && seen.insert(key.clone()) {
            ordered.push(key.clone());
        }
    }
    for row in &group.pending_rows {
        let key = format!("{}:{}", row.source_kind, row.source_id);
        if seen.insert(key.clone()) {
            ordered.push(key);
        }
    }
    ordered
}

fn build_story_group_narration(
    keys: &[String],
    eligible: &HashMap<String, BriefingRefreshSource>,
) -> String {
    let narration = keys
        .iter()
        .filter_map(|key| eligible.get(key))
        .map(|source| {
            source
                .summary
                .as_deref()
                .map(str::trim)
                .filter(|value| !value.is_empty())
                .map_or_else(
                    || source.title.clone(),
                    |summary| format!("{}. {}", source.title, summary),
                )
        })
        .collect::<Vec<_>>()
        .join("\n\n");
    if narration.is_empty() {
        "News story".to_owned()
    } else {
        narration
    }
}

async fn merge_into_active_story_group(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
    target_segment_id: i64,
    group: &PlannedNewsStoryGroup,
) -> Result<bool, sqlx::Error> {
    let Some((status, raw_existing_keys)) = sqlx::query_as::<_, (String, Value)>(
        r#"
        SELECT status, source_keys::jsonb
        FROM briefing_segments
        WHERE id = $1::bigint
          AND user_id = $2::bigint
          AND lens_id = $3::bigint
          AND segment_kind = 'story_group'
        FOR UPDATE
        "#,
    )
    .bind(target_segment_id)
    .bind(user_id)
    .bind(group.lens.id)
    .fetch_optional(&mut **transaction)
    .await?
    else {
        return Ok(false);
    };
    if !matches!(status.as_str(), "active" | "degraded") {
        return Ok(false);
    }
    let live_existing_keys = json_strings(&raw_existing_keys);
    let pending_keys = pending_source_keys_in_order(group);
    let pending_set: HashSet<&str> = pending_keys.iter().map(String::as_str).collect();
    let all_keys = group
        .source_keys
        .iter()
        .chain(live_existing_keys.iter())
        .cloned()
        .collect::<BTreeSet<_>>()
        .into_iter()
        .collect::<Vec<_>>();
    let eligible = load_eligible_sources_for_keys(transaction, user_id, &all_keys).await?;
    let has_eligible_existing = live_existing_keys
        .iter()
        .any(|key| !pending_set.contains(key.as_str()) && eligible.contains_key(key));
    if !has_eligible_existing {
        return Ok(false);
    }
    let mut merged_keys = Vec::new();
    let mut seen = HashSet::new();
    for key in &group.source_keys {
        if eligible.contains_key(key) && seen.insert(key.clone()) {
            merged_keys.push(key.clone());
        }
    }
    for key in &live_existing_keys {
        if eligible.contains_key(key) && seen.insert(key.clone()) {
            merged_keys.push(key.clone());
        }
    }
    let narration = build_story_group_narration(&merged_keys, &eligible);
    sqlx::query(
        r#"
        UPDATE briefing_segments
        SET source_keys = $2,
            event_groups = $3,
            narration_text = $4,
            created_at = timezone('UTC', clock_timestamp()),
            updated_at = timezone('UTC', clock_timestamp())
        WHERE id = $1::bigint
        "#,
    )
    .bind(target_segment_id)
    .bind(json!(&merged_keys))
    .bind(json!([&merged_keys]))
    .bind(&narration)
    .execute(&mut **transaction)
    .await?;
    Ok(true)
}

async fn full_story_groups_preserve_coverage(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
    groups: &[PlannedNewsStoryGroup],
) -> Result<bool, sqlx::Error> {
    let old = sqlx::query_scalar::<_, Value>(
        "SELECT source_keys::jsonb FROM briefing_segments WHERE user_id = $1::bigint AND segment_kind = 'story_group' AND status IN ('active', 'degraded') FOR UPDATE",
    )
    .bind(user_id)
    .fetch_all(&mut **transaction)
    .await?;
    let old_keys = old.iter().flat_map(json_strings).collect::<Vec<_>>();
    let eligible = load_eligible_sources_for_keys(transaction, user_id, &old_keys).await?;
    let replacement = groups
        .iter()
        .flat_map(|group| &group.source_keys)
        .collect::<HashSet<_>>();
    Ok(eligible.keys().all(|key| replacement.contains(key)))
}

async fn repair_story_groups(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
) -> Result<usize, sqlx::Error> {
    let rows = sqlx::query_as::<_, (i64, Value)>(
        r#"
        SELECT id::bigint, source_keys::jsonb
        FROM briefing_segments
        WHERE user_id = $1::bigint
          AND segment_kind = 'story_group'
          AND status IN ('active', 'degraded')
        ORDER BY id
        FOR UPDATE
        "#,
    )
    .bind(user_id)
    .fetch_all(&mut **transaction)
    .await?;
    if rows.is_empty() {
        return Ok(0);
    }
    let all_keys = rows
        .iter()
        .flat_map(|(_, keys)| json_strings(keys))
        .collect::<BTreeSet<_>>()
        .into_iter()
        .collect::<Vec<_>>();
    let eligible = load_eligible_sources_for_keys(transaction, user_id, &all_keys).await?;
    let mut repaired = 0_usize;
    for (segment_id, raw_keys) in rows {
        let keys = json_strings(&raw_keys);
        let kept = keys
            .iter()
            .filter(|key| eligible.contains_key(*key))
            .cloned()
            .collect::<Vec<_>>();
        if kept.len() == keys.len() {
            continue;
        }
        if kept.is_empty() {
            sqlx::query(
                "UPDATE briefing_segments SET status = 'retired', updated_at = timezone('UTC', clock_timestamp()) WHERE id = $1::bigint",
            )
            .bind(segment_id)
            .execute(&mut **transaction)
            .await?;
        } else {
            let narration = build_story_group_narration(&kept, &eligible);
            sqlx::query(
                r#"
                UPDATE briefing_segments
                SET source_keys = $2, event_groups = $3, narration_text = $4,
                    updated_at = timezone('UTC', clock_timestamp())
                WHERE id = $1::bigint
                "#,
            )
            .bind(segment_id)
            .bind(json!(&kept))
            .bind(json!([&kept]))
            .bind(&narration)
            .execute(&mut **transaction)
            .await?;
        }
        repaired += 1;
    }
    Ok(repaired)
}

pub(super) async fn load_news_roundup_batches(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
    mode: BriefingRefreshMode,
    config: &BriefingRefreshConfig,
) -> Result<Vec<BriefingNewsRoundupBatch>, BriefingRefreshRepositoryError> {
    let lenses = active_lenses(transaction, user_id)
        .await?
        .into_iter()
        .filter(|lens| lens.tier == "news")
        .collect::<Vec<_>>();
    if lenses.is_empty() {
        return Ok(Vec::new());
    }
    let full = mode == BriefingRefreshMode::Full;
    let rows = sqlx::query_as::<_, StoryGroupSegmentRow>(
        r#"
        SELECT segment.id::bigint AS id, segment.lens_id::bigint AS lens_id,
               segment.source_keys::jsonb AS source_keys, segment.created_at
        FROM briefing_segments AS segment
        JOIN briefing_lenses AS lens ON lens.id = segment.lens_id
        WHERE segment.user_id = $1::bigint
          AND segment.segment_kind = 'story_group'
          AND segment.status IN ('active', 'degraded')
          AND lens.status = 'active'
          AND lens.tier = 'news'
          AND (
              $2::boolean IS TRUE OR NOT EXISTS (
                  SELECT 1 FROM briefing_news_roundups AS roundup
                  WHERE roundup.user_id = $1::bigint
                    AND roundup.status IN ('active', 'degraded')
                    AND roundup.story_segment_ids @> ARRAY[segment.id::bigint]
              )
          )
        ORDER BY segment.created_at ASC, segment.id ASC
        "#,
    )
    .bind(user_id)
    .bind(full)
    .fetch_all(&mut **transaction)
    .await?;
    if rows.is_empty() {
        return Ok(Vec::new());
    }
    let all_keys = rows
        .iter()
        .flat_map(|row| json_strings(&row.source_keys))
        .collect::<BTreeSet<_>>()
        .into_iter()
        .collect::<Vec<_>>();
    let eligible = load_eligible_sources_for_keys(transaction, user_id, &all_keys).await?;
    let mut rows_by_lens: HashMap<i64, Vec<(BriefingStoryGroupRef, NaiveDateTime)>> =
        HashMap::new();
    for row in rows {
        let keys = json_strings(&row.source_keys)
            .into_iter()
            .filter(|key| eligible.contains_key(key))
            .collect::<Vec<_>>();
        if keys.is_empty() {
            continue;
        }
        rows_by_lens.entry(row.lens_id).or_default().push((
            BriefingStoryGroupRef {
                segment_id: row.id,
                source_keys: keys,
            },
            row.created_at,
        ));
    }
    let lenses_with_active_roundup: HashSet<i64> = if full {
        HashSet::new()
    } else {
        sqlx::query_scalar::<_, i64>(
            r#"
            SELECT DISTINCT lens_id::bigint
            FROM briefing_news_roundups
            WHERE user_id = $1::bigint
              AND status IN ('active', 'degraded')
            "#,
        )
        .bind(user_id)
        .fetch_all(&mut **transaction)
        .await?
        .into_iter()
        .collect()
    };
    let now = Utc::now().naive_utc();
    let mut batches = Vec::new();
    for lens in lenses {
        let Some(entries) = rows_by_lens.remove(&lens.id) else {
            continue;
        };
        let ready = full
            || !lenses_with_active_roundup.contains(&lens.id)
            || entries.len() >= config.window_min
            || entries.first().is_some_and(|(_, created)| {
                (now - *created).num_seconds() >= config.pending_max_age_seconds
            });
        if !ready {
            continue;
        }
        let mut story_groups = Vec::with_capacity(entries.len());
        let mut sources = Vec::new();
        let mut seen = HashSet::new();
        for (group, _) in entries {
            for key in &group.source_keys {
                if seen.insert(key.clone())
                    && let Some(source) = eligible.get(key)
                {
                    sources.push(source.clone());
                }
            }
            story_groups.push(group);
        }
        if !story_groups.is_empty() && !sources.is_empty() {
            batches.push(BriefingNewsRoundupBatch {
                lens,
                story_groups,
                sources,
            });
        }
    }
    Ok(batches)
}

pub(super) async fn load_news_roundup_compactions(
    transaction: &mut Transaction<'_, Postgres>,
    user_id: i64,
) -> Result<Vec<BriefingNewsRoundupCompactionBatch>, BriefingRefreshRepositoryError> {
    let roundups = sqlx::query_as::<_, RoundupRow>(
        r#"
        SELECT roundup.id::bigint AS id, roundup.lens_id::bigint AS lens_id,
               lens.key AS lens_key, lens.tier AS lens_tier, lens.title AS lens_title,
               lens.deck AS lens_deck, lens.position AS lens_position,
               roundup.story_segment_ids,
               roundup.source_keys::jsonb AS source_keys,
               roundup.event_groups::jsonb AS event_groups
        FROM briefing_news_roundups AS roundup
        JOIN briefing_lenses AS lens ON lens.id = roundup.lens_id
        WHERE roundup.user_id = $1::bigint
          AND roundup.status IN ('active', 'degraded')
          AND lens.status = 'active'
          AND lens.tier = 'news'
        ORDER BY lens.position, lens.id, roundup.created_at DESC, roundup.id DESC
        "#,
    )
    .bind(user_id)
    .fetch_all(&mut **transaction)
    .await?;
    if roundups.is_empty() {
        return Ok(Vec::new());
    }
    let all_story_ids = roundups
        .iter()
        .flat_map(|row| row.story_segment_ids.iter().copied())
        .collect::<BTreeSet<_>>()
        .into_iter()
        .collect::<Vec<_>>();
    let active_stories = sqlx::query_as::<_, (i64, Value)>(
        r#"
        SELECT id::bigint, source_keys::jsonb
        FROM briefing_segments
        WHERE user_id = $1::bigint
          AND id = ANY($2::bigint[])
          AND segment_kind = 'story_group'
          AND status IN ('active', 'degraded')
        "#,
    )
    .bind(user_id)
    .bind(&all_story_ids)
    .fetch_all(&mut **transaction)
    .await?
    .into_iter()
    .map(|(id, keys)| (id, json_strings(&keys)))
    .collect::<HashMap<_, _>>();
    let all_keys = roundups
        .iter()
        .flat_map(|row| json_strings(&row.source_keys))
        .chain(
            active_stories
                .values()
                .flat_map(|keys| keys.iter().cloned()),
        )
        .collect::<BTreeSet<_>>()
        .into_iter()
        .collect::<Vec<_>>();
    let eligible = load_eligible_sources_for_keys(transaction, user_id, &all_keys).await?;
    let read_keys =
        crate::briefing::read_source_keys(&mut *transaction, user_id, &all_keys).await?;
    let draining: HashSet<i64> = sqlx::query_scalar::<_, i64>(
        "SELECT id::bigint FROM briefing_lenses WHERE user_id = $1::bigint AND NOT accepts_news",
    )
    .bind(user_id)
    .fetch_all(&mut **transaction)
    .await?
    .into_iter()
    .collect();

    let mut by_lens: BTreeMap<i64, Vec<RoundupRow>> = BTreeMap::new();
    for roundup in roundups {
        by_lens.entry(roundup.lens_id).or_default().push(roundup);
    }
    let mut batches = Vec::new();
    for (lens_id, lens_roundups) in by_lens {
        let mut repair_ids = HashSet::new();
        let mut small_ids = Vec::new();
        for roundup in &lens_roundups {
            let keys = json_strings(&roundup.source_keys);
            let has_eligible = keys.iter().any(|key| eligible.contains_key(key));
            // Reading stories retires individual story groups and dims links in place; never pay
            // the LLM to rewrite a roundup because a subset of its stories was read. Repair only
            // when an unread source lost eligibility (e.g. subscription loss or deletion).
            let lost_unread_source = keys
                .iter()
                .any(|key| !eligible.contains_key(key) && !read_keys.contains(key));
            if has_eligible && lost_unread_source {
                repair_ids.insert(roundup.id);
            }
            let event_count = roundup
                .event_groups
                .as_ref()
                .map_or(roundup.story_segment_ids.len(), event_group_count);
            if has_eligible && (1..=2).contains(&event_count) {
                small_ids.push(roundup.id);
            }
        }
        if draining.contains(&lens_id) || small_ids.len() < 2 {
            small_ids.clear();
        }
        let repair_required = !repair_ids.is_empty();
        repair_ids.extend(small_ids);
        if repair_ids.is_empty() {
            continue;
        }
        let mut donor_roundup_ids = Vec::new();
        let mut story_groups = Vec::new();
        let mut seen_stories = HashSet::new();
        let mut sources = Vec::new();
        let mut seen_sources = HashSet::new();
        for roundup in &lens_roundups {
            if !repair_ids.contains(&roundup.id) {
                continue;
            }
            donor_roundup_ids.push(roundup.id);
            for story_id in &roundup.story_segment_ids {
                if !seen_stories.insert(*story_id) {
                    continue;
                }
                let Some(keys) = active_stories.get(story_id) else {
                    continue;
                };
                let kept = keys
                    .iter()
                    .filter(|key| eligible.contains_key(*key))
                    .cloned()
                    .collect::<Vec<_>>();
                if kept.is_empty() {
                    continue;
                }
                for key in &kept {
                    if seen_sources.insert(key.clone())
                        && let Some(source) = eligible.get(key)
                    {
                        sources.push(source.clone());
                    }
                }
                story_groups.push(BriefingStoryGroupRef {
                    segment_id: *story_id,
                    source_keys: kept,
                });
            }
        }
        let first = &lens_roundups[0];
        batches.push(BriefingNewsRoundupCompactionBatch {
            lens: BriefingRefreshLens {
                id: first.lens_id,
                key: first.lens_key.clone(),
                tier: first.lens_tier.clone(),
                title: first.lens_title.clone(),
                deck: first.lens_deck.clone(),
                position: first.lens_position,
            },
            donor_roundup_ids,
            story_groups,
            sources,
            repair_required,
        });
    }
    Ok(batches)
}
