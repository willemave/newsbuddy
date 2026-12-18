use std::collections::HashMap;
use std::sync::Arc;

use chrono::Utc;
use futures_util::stream::{self, StreamExt};
#[cfg(test)]
use newsly_db::BriefingRefreshSource;
use newsly_db::{
    ApplyBriefingLensAssignmentOutcome, BriefingCompactionKind, BriefingEmbeddingUsage,
    BriefingPendingIdentity, BriefingRefreshLens, BriefingRefreshMode, BriefingRefreshPublication,
    ComposedBriefingAppend, ComposedBriefingCompaction, ComposedBriefingSegment,
    ComposedNewsRoundup, ComposedNewsRoundupCompaction, PrepareBriefingRefreshOutcome,
    PreparedBriefingRefresh, PublishBriefingStoryGroupsOutcome, apply_briefing_lens_assignment,
    briefing_prompt_version, prepare_briefing_refresh, publish_briefing_story_groups,
};
use newsly_providers::{
    BriefingCompositionGateway, BriefingCompositionRequest, NewsCategoryGateway, NewsFilterGateway,
};
use newsly_queue::{OwnedWorkPlan, QueueKernel, TaskResult, TaskType};
use serde_json::Value;
use sqlx::PgPool;
use thiserror::Error;

use crate::{HandlerExecution, HandlerFuture, HandlerInterruptionPolicy, LeaseHealth, TaskHandler};

use super::config::BriefingRefreshWorkerConfig;
use super::finalizer::BriefingRefreshFinalizer;
use super::stale_assignment::{defer_after_other_wait, stale_assignment};

mod composition;
mod diagnostics;
mod semantic_failure;
mod stale_cards;
use super::EMBEDDING_PROVIDER;
use super::planning::{PlannedBriefingWindow, pack_story_group_windows, plan_windows};
use super::semantic_lenses::plan_semantic_lenses;
use composition::{build_story_groups, compose_unit, composition_is_ready, composition_source};
use stale_cards::recompose_stale_cards;

#[derive(Debug, Clone)]
pub struct BriefingRefreshWorkerServices {
    pub(super) pool: PgPool,
    pub(super) queue: QueueKernel,
    pub(super) gateway: BriefingCompositionGateway,
    pub(super) filter_gateway: NewsFilterGateway,
    category_gateway: NewsCategoryGateway,
    config: BriefingRefreshWorkerConfig,
}

impl BriefingRefreshWorkerServices {
    pub const fn new(
        pool: PgPool,
        queue: QueueKernel,
        gateway: BriefingCompositionGateway,
        filter_gateway: NewsFilterGateway,
        category_gateway: NewsCategoryGateway,
        config: BriefingRefreshWorkerConfig,
    ) -> Self {
        Self {
            pool,
            queue,
            gateway,
            filter_gateway,
            category_gateway,
            config,
        }
    }
}

#[derive(Debug, Clone)]
pub struct BriefingRefreshHandler {
    services: Arc<BriefingRefreshWorkerServices>,
}

impl BriefingRefreshHandler {
    pub fn new(services: Arc<BriefingRefreshWorkerServices>) -> Self {
        Self { services }
    }
}

impl TaskHandler for BriefingRefreshHandler {
    fn task_type(&self) -> TaskType {
        TaskType::BriefingRefresh
    }

    fn interruption_policy(&self) -> HandlerInterruptionPolicy {
        // Finish bounded filter/naming accounting after cancellation; publish only while owned.
        HandlerInterruptionPolicy::DrainBounded
    }

    fn execute(&self, plan: Arc<OwnedWorkPlan>, lease: LeaseHealth) -> HandlerFuture<'_> {
        let services = Arc::clone(&self.services);
        Box::pin(async move { execute_refresh(&services, &plan, lease).await })
    }
}

async fn execute_refresh(
    services: &BriefingRefreshWorkerServices,
    plan: &OwnedWorkPlan,
    mut lease: LeaseHealth,
) -> HandlerExecution {
    let Some(user_id) = plan
        .payload
        .get("user_id")
        .and_then(Value::as_i64)
        .filter(|value| *value > 0)
    else {
        return plain_failure("briefing_refresh requires a positive user_id", false);
    };
    if plan.owner_user_id != Some(user_id) {
        return plain_failure(
            "briefing_refresh owner_user_id does not match its payload user_id",
            false,
        );
    }
    let mode = match BriefingRefreshMode::try_from(
        plan.payload
            .get("mode")
            .and_then(Value::as_str)
            .unwrap_or("append"),
    ) {
        Ok(mode) => mode,
        Err(error) => return plain_failure(error.to_string(), false),
    };

    // Nightly maintenance has its own worker. Avoid starting paid composition
    // while it holds this user's routing generation; nightly work reciprocally
    // defers behind an already running normal refresh.
    match sqlx::query_scalar::<_, bool>("SELECT EXISTS(SELECT 1 FROM processing_tasks WHERE owner_user_id=$1::bigint AND task_type='recluster_news_lenses' AND status='processing' AND lease_expires_at>timezone('UTC',clock_timestamp()))")
        .bind(user_id).fetch_one(&services.pool).await {
        Ok(true) => return defer_after_other_wait(plan.task_id, 30),
        Ok(false) => {},
        Err(error) => return plain_failure(error.to_string(), true),
    }

    let mut repository_config = services.config.repository.clone();
    let initial = match sqlx::query_scalar::<_, bool>("SELECT EXISTS(SELECT 1 FROM onboarding_first_edition_runs WHERE user_id=$1::bigint AND status='active' AND NOT news_seed_settled)").bind(user_id).fetch_one(&services.pool).await {
        Ok(value) => value, Err(error) => return plain_failure(error.to_string(), true),
    };
    let progressive = initial && mode != BriefingRefreshMode::Full;
    if initial {
        repository_config.pending_max_age_seconds = 0;
        repository_config.story_group_coalesce_seconds = 0;
    }
    let filter_pass =
        match super::filtering::filter_news(services, plan.task_id, user_id, &mut lease).await {
            Ok(pass) => pass,
            Err(error) => return plain_failure(error.to_string(), true),
        };
    let preparation = {
        let mut transaction = match services.pool.begin().await {
            Ok(transaction) => transaction,
            Err(error) => return plain_failure(error.to_string(), true),
        };
        let preparation = match prepare_briefing_refresh(
            &mut transaction,
            plan.task_id,
            user_id,
            mode,
            &repository_config,
            &filter_pass,
            lease.claim().lease_token.get(),
        )
        .await
        {
            Ok(preparation) => preparation,
            Err(newsly_db::BriefingRefreshRepositoryError::FilterChanged) => {
                return defer_after_other_wait(plan.task_id, 1);
            }
            Err(error) => return plain_failure(error.to_string(), true),
        };
        if let Err(error) = transaction.commit().await {
            return plain_failure(error.to_string(), true);
        }
        preparation
    };
    let seed = match preparation {
        PrepareBriefingRefreshOutcome::Disabled { version } => {
            tracing::info!(
                task_id = plan.task_id,
                user_id,
                version,
                "Briefing refresh skipped because the owner is inactive"
            );
            return HandlerExecution::from_result(TaskResult::ok());
        }
        PrepareBriefingRefreshOutcome::Ready(seed) => seed,
    };
    if lease.ownership_lost() {
        return plain_failure("queue lease was lost before Briefing lens planning", true);
    }
    let readiness = match super::warm_news::ready_news(
        &services.pool,
        &seed.lens_assignment.pending_sources,
        services.gateway.embedding_model(),
    )
    .await
    {
        Ok(readiness) => readiness,
        Err(error) => return plain_failure(error.to_string(), true),
    };
    tracing::info!(
        task_id = plan.task_id,
        user_id,
        cached_sources = readiness.sources.len(),
        missing_sources = readiness.missing.keys.len(),
        failed_sources = readiness.failed.len(),
        "Briefing shared-vector readiness checked"
    );
    let mut semantic_seed = seed.clone();
    let preloaded_vectors: HashMap<i64, Vec<f64>> = readiness
        .sources
        .iter()
        .zip(&readiness.vectors)
        .map(|(source, vector)| (source.source_id, vector.clone()))
        .collect();
    semantic_seed.lens_assignment.pending_sources = readiness.sources;
    let mut cached_vectors = readiness.vectors;
    let failed_sources = readiness.failed;
    let missing = readiness.missing;
    let mut waiting_for_news = !missing.keys.is_empty() || filter_pass.more_work;
    let lens_planning_started = std::time::Instant::now();
    let category_usage = crate::agent_usage::AgentUsageRecorder::new(
        services.pool.clone(),
        crate::agent_usage::AgentUsageAttribution {
            operation: "briefing.route_category".to_owned(),
            source: "queue".to_owned(),
            task_id: plan.task_id,
            content_id: None,
            session_id: None,
            message_id: None,
            user_id: Some(user_id),
        },
    );
    let routes = super::category_routing::route_pending(
        &services.category_gateway,
        &semantic_seed,
        &lease,
        &category_usage,
    )
    .await;
    // Metering is independent of later naming, snapshot invalidation and publication.
    category_usage.finish().await;
    if lease.ownership_lost() {
        return plain_failure("queue lease was lost during category routing", true);
    }
    // A bounded routing pass may leave an undispatched suffix. Keep its source
    // and vector identities aligned. Full assigns the omitted suffix to general news;
    // incremental work leaves it pending for the successor.
    waiting_for_news |= routes.len() < semantic_seed.lens_assignment.pending_sources.len();
    semantic_seed
        .lens_assignment
        .pending_sources
        .truncate(routes.len());
    cached_vectors.truncate(routes.len());
    let mut lens_plan = {
        // Drain bounded naming calls so completed sibling usage reaches accounting.
        // Every provider attempt checks ownership before dispatching or retrying.
        let result = plan_semantic_lenses(
            &services.gateway,
            &semantic_seed,
            &repository_config,
            &routes,
            cached_vectors,
            if progressive {
                super::semantic_lenses::LENS_NAMING_PARALLELISM
            } else {
                usize::MAX
            },
            &lease,
        )
        .await;
        match result {
            Ok(plan) => plan,
            Err(error) => {
                let mut reason = error.to_string();
                let usages = error.observed_usage();
                if let Err(accounting_error) = semantic_failure::persist_observed_usage(
                    &services.pool,
                    plan.task_id,
                    user_id,
                    usages,
                )
                .await
                {
                    tracing::error!(
                        task_id = plan.task_id,
                        user_id,
                        usage_count = usages.len(),
                        error = %accounting_error,
                        "failed to persist observed semantic planning usage"
                    );
                    reason =
                        format!("{reason}; observed usage persistence failed: {accounting_error}");
                }
                return plain_failure(reason, true);
            }
        }
    };
    // Completed naming observations survive lease loss and every later database outcome.
    // Clear the product plan's copy only after the independent ledger commits, so assignment
    // finalization cannot bill those same calls again.
    if let Err(error) = semantic_failure::persist_completed_usage(
        &services.pool,
        plan.task_id,
        user_id,
        &mut lens_plan.usage,
    )
    .await
    {
        return plain_failure(error.to_string(), true);
    }
    tracing::info!(
        task_id = plan.task_id,
        user_id,
        elapsed_ms = lens_planning_started.elapsed().as_millis(),
        new_categories = lens_plan.new_lenses.len(),
        progressive,
        "Briefing category planning completed"
    );
    if lease.ownership_lost() {
        return plain_failure("queue lease was lost after Briefing lens planning", true);
    }
    super::semantic_lenses::assign_failed_sources(&mut lens_plan, &seed, &failed_sources);
    super::semantic_lenses::complete_full_assignments(&mut lens_plan, &seed);
    let new_category_keys = lens_plan
        .new_lenses
        .iter()
        .map(|lens| lens.key.clone())
        .collect::<Vec<_>>();
    let composition_fence = seed.claim_fence.clone();
    let prepared = {
        let mut transaction = match services.pool.begin().await {
            Ok(transaction) => transaction,
            Err(error) => return plain_failure(error.to_string(), true),
        };
        let outcome = match apply_briefing_lens_assignment(
            &mut transaction,
            seed,
            &lens_plan,
            &repository_config,
        )
        .await
        {
            Ok(outcome) => outcome,
            Err(error) => return plain_failure(error.to_string(), true),
        };
        let prepared = match outcome {
            ApplyBriefingLensAssignmentOutcome::Stale => {
                // Drop any partial assignment and its row locks before scheduling a fresh
                // snapshot. No stale product writes may commit.
                if let Err(error) = transaction.rollback().await {
                    return plain_failure(error.to_string(), true);
                }
                return stale_assignment(
                    plan.task_id,
                    user_id,
                    plan.retry_count,
                    &plan.payload,
                    Utc::now().timestamp(),
                );
            }
            ApplyBriefingLensAssignmentOutcome::Ready(prepared) => prepared,
        };
        if let Err(error) = services
            .queue
            .enqueue_many_in_transaction(&mut transaction, missing.requests())
            .await
        {
            return plain_failure(error.to_string(), true);
        }
        if let Err(error) = transaction.commit().await {
            return plain_failure(error.to_string(), true);
        }
        prepared
    };
    if lease.ownership_lost() {
        return plain_failure("queue lease was lost before Briefing story grouping", true);
    }

    // Step 1: cluster lens-assigned News into durable story groups before prose composition.
    let (planned_story_groups, stage1_embedding_usage) =
        build_story_groups(services, &prepared, &preloaded_vectors).await;
    if lease.ownership_lost() {
        return plain_failure("queue lease was lost during Briefing story grouping", true);
    }
    let prepared = {
        let mut transaction = match services.pool.begin().await {
            Ok(transaction) => transaction,
            Err(error) => return plain_failure(error.to_string(), true),
        };
        let outcome = match publish_briefing_story_groups(
            &mut transaction,
            &prepared,
            &composition_fence,
            &planned_story_groups,
            &stage1_embedding_usage,
            &repository_config,
        )
        .await
        {
            Ok(outcome) => outcome,
            Err(error) => return plain_failure(error.to_string(), true),
        };
        let prepared = match outcome {
            PublishBriefingStoryGroupsOutcome::Stale => {
                if let Err(error) = transaction.rollback().await {
                    return plain_failure(error.to_string(), true);
                }
                return stale_assignment(
                    plan.task_id,
                    user_id,
                    plan.retry_count,
                    &plan.payload,
                    Utc::now().timestamp(),
                );
            }
            PublishBriefingStoryGroupsOutcome::Ready {
                prepared,
                published_groups,
                repaired_groups,
            } => {
                tracing::info!(
                    task_id = plan.task_id,
                    user_id,
                    published_groups,
                    repaired_groups,
                    "Briefing Stage 1 story groups published"
                );
                prepared
            }
        };
        if let Err(error) = transaction.commit().await {
            return plain_failure(error.to_string(), true);
        }
        prepared
    };
    if lease.ownership_lost() {
        return plain_failure("queue lease was lost before Briefing composition", true);
    }

    let external = build_publication(
        services,
        prepared,
        &composition_fence,
        progressive,
        &new_category_keys,
    );
    tokio::pin!(external);
    let publication = tokio::select! {
        result = &mut external => result,
        () = lease.wait_for_ownership_loss() => {
            return plain_failure("queue lease was lost during Briefing composition", true);
        }
    };
    let publication = match publication {
        Ok(publication) => publication,
        Err(error) => return plain_failure(error.to_string(), error.retryable()),
    };
    if lease.ownership_lost() {
        return plain_failure("queue lease was lost after Briefing composition", true);
    }
    HandlerExecution::with_finalizer(
        TaskResult::ok(),
        BriefingRefreshFinalizer::new(
            services.queue.clone(),
            publication,
            repository_config,
            plan.payload
                .get("stale_recoveries")
                .and_then(Value::as_u64)
                .unwrap_or(0),
            waiting_for_news,
            missing,
        ),
    )
}

async fn select_append_units(
    services: &BriefingRefreshWorkerServices,
    prepared: &PreparedBriefingRefresh,
    progressive: bool,
    new_category_keys: &[String],
    context: CompositionContext<'_>,
) -> Result<(Vec<CompositionUnit>, Vec<BriefingEmbeddingUsage>), BriefingRefreshExecutionError> {
    let mut units = Vec::new();
    let mut embedding_usage = Vec::new();
    let mut ordinal = 0;

    let mut card_units = Vec::new();
    for batch in &prepared.append_batches {
        let planned = plan_windows(
            &services.pool,
            &services.gateway,
            &batch.sources,
            &batch.lens.tier,
            services.config.repository.news_window_max,
            services.config.event_similarity,
            services.config.embedding_batch_size,
        )
        .await;
        embedding_usage.extend(planned.embedding_batches.into_iter().map(|batch| {
            BriefingEmbeddingUsage {
                provider: EMBEDDING_PROVIDER.to_owned(),
                model: batch.model,
                provider_response_id: batch.provider_response_id,
                usage: batch.usage,
            }
        }));
        let pending_by_source = batch
            .pending_rows
            .iter()
            .map(|pending| {
                (
                    format!("{}:{}", pending.source_kind, pending.source_id),
                    pending.clone(),
                )
            })
            .collect::<HashMap<_, _>>();
        let take = if prepared.mode == BriefingRefreshMode::Full {
            planned.windows.len()
        } else {
            planned.windows.len().min(1)
        };
        for window in planned.windows.into_iter().take(take) {
            let pending_rows = window
                .sources
                .iter()
                .map(|source| {
                    pending_by_source
                        .get(&source.source_key)
                        .cloned()
                        .ok_or_else(|| {
                            BriefingRefreshExecutionError::MissingPendingSource(
                                source.source_key.clone(),
                            )
                        })
                })
                .collect::<Result<Vec<_>, _>>()?;
            let unit = CompositionUnit {
                ordinal: 0,
                lens: batch.lens.clone(),
                window,
                kind: CompositionUnitKind::Append { pending_rows },
            };
            if progressive
                && !composition_is_ready(services.gateway.model_spec(), &unit, context).await?
            {
                continue;
            }
            card_units.push(unit);
        }
    }

    // Step 2: News prose roundups built directly from Stage 1 durable story groups.
    let mut roundup_batches = prepared.news_roundup_batches.iter().collect::<Vec<_>>();
    if progressive {
        roundup_batches.sort_by_key(|batch| {
            (
                !new_category_keys.contains(&batch.lens.key),
                batch.lens.position,
            )
        });
    }
    let mut news_units = Vec::new();
    let mut news_selected = false;
    for batch in roundup_batches {
        if progressive && news_selected {
            continue;
        }
        let packed = pack_story_group_windows(
            &batch.story_groups,
            &batch.sources,
            services.config.repository.news_window_max,
        );
        let take = if prepared.mode == BriefingRefreshMode::Full {
            packed.len()
        } else {
            packed.len().min(1)
        };
        for window in packed.into_iter().take(take) {
            let unit = CompositionUnit {
                ordinal: 0,
                lens: batch.lens.clone(),
                window: window.window,
                kind: CompositionUnitKind::NewsRoundupAppend {
                    story_segment_ids: window.story_segment_ids,
                },
            };
            if progressive {
                if !composition_is_ready(services.gateway.model_spec(), &unit, context).await? {
                    continue;
                }
                news_units.push(unit);
                news_selected = true;
            } else {
                news_units.push(unit);
            }
        }
    }

    let ordered = if progressive {
        news_units.into_iter().chain(card_units)
    } else {
        card_units.into_iter().chain(news_units)
    };
    for mut unit in ordered {
        unit.ordinal = ordinal;
        units.push(unit);
        ordinal += 1;
    }

    Ok((units, embedding_usage))
}

async fn build_publication(
    services: &BriefingRefreshWorkerServices,
    prepared: PreparedBriefingRefresh,
    fence: &newsly_db::BriefingRefreshClaimFence,
    progressive: bool,
    new_category_keys: &[String],
) -> Result<BriefingRefreshPublication, BriefingRefreshExecutionError> {
    let mut compaction_selected = vec![false; prepared.compaction_batches.len()];
    let mut roundup_compaction_selected = vec![false; prepared.news_roundup_compactions.len()];
    let context = CompositionContext {
        pool: &services.pool,
        task_id: prepared.task_id,
        user_id: prepared.user_id,
        fence,
    };
    let (mut units, mut embedding_usage) =
        select_append_units(services, &prepared, progressive, new_category_keys, context).await?;
    let mut ordinal = units.len();

    let mut stale_card_candidates = Vec::new();
    for (batch_index, batch) in prepared
        .compaction_batches
        .iter()
        .enumerate()
        .filter(|_| !progressive)
    {
        let planned = plan_windows(
            &services.pool,
            &services.gateway,
            &batch.sources,
            &batch.lens.tier,
            services.config.repository.news_window_max,
            services.config.event_similarity,
            services.config.embedding_batch_size,
        )
        .await;
        embedding_usage.extend(planned.embedding_batches.into_iter().map(|batch| {
            BriefingEmbeddingUsage {
                provider: EMBEDDING_PROVIDER.to_owned(),
                model: batch.model,
                provider_response_id: batch.provider_response_id,
                usage: batch.usage,
            }
        }));
        if !batch.repair_required && planned.windows.len() >= batch.donors.len() {
            continue;
        }
        let is_stale_card = batch.kind == BriefingCompactionKind::StaleCard;
        if !is_stale_card {
            compaction_selected[batch_index] = true;
        }
        for window in planned.windows {
            let unit = CompositionUnit {
                ordinal,
                lens: batch.lens.clone(),
                window,
                kind: CompositionUnitKind::Compaction { batch_index },
            };
            ordinal += 1;
            if is_stale_card {
                stale_card_candidates.push((batch_index, unit));
            } else {
                units.push(unit);
            }
        }
    }

    for (batch_index, batch) in prepared
        .news_roundup_compactions
        .iter()
        .enumerate()
        .filter(|_| !progressive)
    {
        let packed = pack_story_group_windows(
            &batch.story_groups,
            &batch.sources,
            services.config.repository.news_window_max,
        );
        if !batch.repair_required && packed.len() >= batch.donor_roundup_ids.len() {
            continue;
        }
        roundup_compaction_selected[batch_index] = true;
        for window in packed {
            units.push(CompositionUnit {
                ordinal,
                lens: batch.lens.clone(),
                window: window.window,
                kind: CompositionUnitKind::NewsRoundupCompaction {
                    batch_index,
                    story_segment_ids: window.story_segment_ids,
                },
            });
            ordinal += 1;
        }
    }

    let gateway = &services.gateway;
    let max_attempts = super::config::MAX_COMPOSE_ATTEMPTS;
    let parallelism = services.config.compose_parallelism;
    // Required work first. Older cards are recomposed only once it has all succeeded, so a
    // failed append never throws away paid card compositions.
    let mut composed = stream::iter(
        units
            .into_iter()
            .map(|unit| async move { compose_unit(gateway, unit, max_attempts, context).await }),
    )
    .buffer_unordered(parallelism)
    .collect::<Vec<_>>()
    .await
    .into_iter()
    .collect::<Result<Vec<_>, _>>()?;
    composed.extend(
        recompose_stale_cards(
            gateway,
            stale_card_candidates,
            &mut compaction_selected,
            parallelism,
            context,
        )
        .await?,
    );
    composed.sort_by_key(|unit| unit.ordinal);

    let mut append_segments = Vec::new();
    let mut compacted_segments = vec![Vec::new(); prepared.compaction_batches.len()];
    let mut roundup_appends = Vec::new();
    let mut compacted_roundups = vec![Vec::new(); prepared.news_roundup_compactions.len()];
    for unit in composed {
        match unit.kind {
            CompositionUnitKind::Append { pending_rows } => {
                append_segments.push(ComposedBriefingAppend {
                    pending_rows,
                    segment: unit.segment,
                });
            }
            CompositionUnitKind::Compaction { batch_index } => {
                compacted_segments[batch_index].push(unit.segment);
            }
            CompositionUnitKind::NewsRoundupAppend { story_segment_ids } => {
                roundup_appends.push(ComposedNewsRoundup {
                    story_segment_ids,
                    segment: unit.segment,
                });
            }
            CompositionUnitKind::NewsRoundupCompaction {
                batch_index,
                story_segment_ids,
            } => {
                compacted_roundups[batch_index].push(ComposedNewsRoundup {
                    story_segment_ids,
                    segment: unit.segment,
                });
            }
        }
    }
    let compactions = prepared
        .compaction_batches
        .iter()
        .zip(compacted_segments)
        .zip(compaction_selected)
        .filter_map(|((batch, segments), selected)| {
            selected.then(|| ComposedBriefingCompaction {
                donors: batch.donors.clone(),
                planned_source_keys: batch.planned_source_keys.clone(),
                segments,
                kind: batch.kind,
            })
        })
        .collect();
    let roundup_compactions = prepared
        .news_roundup_compactions
        .iter()
        .zip(compacted_roundups)
        .zip(roundup_compaction_selected)
        .filter_map(|((batch, roundups), selected)| {
            selected.then(|| ComposedNewsRoundupCompaction {
                donor_roundup_ids: batch.donor_roundup_ids.clone(),
                story_segment_ids: batch
                    .story_groups
                    .iter()
                    .map(|group| group.segment_id)
                    .collect(),
                roundups,
            })
        })
        .collect();
    Ok(BriefingRefreshPublication {
        prepared,
        append_segments,
        compactions,
        roundup_appends,
        roundup_compactions,
        embedding_usage,
        finalized_at: Utc::now(),
    })
}

#[derive(Debug, Clone)]
struct CompositionUnit {
    ordinal: usize,
    lens: BriefingRefreshLens,
    window: PlannedBriefingWindow,
    kind: CompositionUnitKind,
}

#[derive(Debug, Clone)]
enum CompositionUnitKind {
    Append {
        pending_rows: Vec<BriefingPendingIdentity>,
    },
    Compaction {
        batch_index: usize,
    },
    NewsRoundupAppend {
        story_segment_ids: Vec<i64>,
    },
    NewsRoundupCompaction {
        batch_index: usize,
        story_segment_ids: Vec<i64>,
    },
}

#[derive(Debug)]
struct ComposedUnit {
    ordinal: usize,
    kind: CompositionUnitKind,
    segment: ComposedBriefingSegment,
}

#[derive(Clone, Copy)]
struct CompositionContext<'a> {
    pool: &'a PgPool,
    task_id: i64,
    user_id: i64,
    fence: &'a newsly_db::BriefingRefreshClaimFence,
}

trait BriefingComposer: Sync {
    fn model_spec(&self) -> &str;
    fn compose(
        &self,
        request: &BriefingCompositionRequest,
        feedback: Option<&str>,
    ) -> impl std::future::Future<
        Output = Result<
            newsly_providers::GeneratedBriefingLayout,
            newsly_providers::BriefingCompositionGatewayError,
        >,
    > + Send;
}

impl BriefingComposer for BriefingCompositionGateway {
    fn model_spec(&self) -> &str {
        Self::model_spec(self)
    }
    async fn compose(
        &self,
        request: &BriefingCompositionRequest,
        feedback: Option<&str>,
    ) -> Result<
        newsly_providers::GeneratedBriefingLayout,
        newsly_providers::BriefingCompositionGatewayError,
    > {
        Self::compose(self, request, feedback).await
    }
}

fn composition_request(unit: &CompositionUnit) -> BriefingCompositionRequest {
    BriefingCompositionRequest {
        lens_title: unit.lens.title.clone(),
        tier: unit.lens.tier.clone(),
        sources: unit.window.sources.iter().map(composition_source).collect(),
    }
}

fn composition_fingerprint(model: &str, request: &BriefingCompositionRequest) -> String {
    let input = format!(
        "{}|{}|{model}|{request:?}",
        briefing_prompt_version(&request.tier),
        newsly_providers::briefing_composition_response_contract(&request.tier)
    );
    newsly_domain::sha256_hex(input.as_bytes())
}

fn plain_failure(message: impl Into<String>, retryable: bool) -> HandlerExecution {
    HandlerExecution::from_result(TaskResult::fail(Some(message.into()), retryable))
}

#[derive(Debug, Error)]
enum BriefingRefreshExecutionError {
    #[error("Briefing attempt persistence failed: {0}")]
    Accounting(#[from] sqlx::Error),
    #[error("Briefing provider transport failed: {0}")]
    Transport(String),
    #[error("Briefing append plan lost pending row for {0}")]
    MissingPendingSource(String),
    #[error(
        "Briefing composition for lens {lens_key:?} failed after {attempts} attempts: {message}"
    )]
    Composition {
        lens_key: String,
        attempts: usize,
        message: String,
    },
}

impl BriefingRefreshExecutionError {
    fn retryable(&self) -> bool {
        matches!(self, Self::Accounting(_) | Self::Transport(_))
    }
}

#[cfg(test)]
mod retry_tests;

#[cfg(test)]
mod tests {
    use super::super::split_model_spec;
    use super::*;

    #[test]
    fn model_specs_split_only_on_the_first_colon() {
        assert_eq!(
            split_model_spec("openrouter:vendor/model:free"),
            ("openrouter", "vendor/model:free")
        );
        assert_eq!(split_model_spec("model"), ("unknown", "model"));
    }

    #[test]
    fn composition_source_preserves_the_owned_provider_boundary() {
        let source = BriefingRefreshSource {
            source_key: "news:4".to_owned(),
            kind: "news".to_owned(),
            id: 4,
            title: "Title".to_owned(),
            original_title: "Title".to_owned(),
            source_name: Some("Source".to_owned()),
            summary: Some("Summary".to_owned()),
            key_points: vec!["Point".to_owned()],
            url: Some("https://example.com".to_owned()),
            image_url: None,
            thumbnail_url: None,
            published_at: None,
            briefing_context: Some("Context".to_owned()),
        };
        let provider = composition_source(&source);
        assert_eq!(provider.source_key, "news:4");
        assert_eq!(provider.briefing_context.as_deref(), Some("Context"));
    }
}
