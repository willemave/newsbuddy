use std::collections::HashMap;

use newsly_db::{
    BriefingEmbeddingUsage, BriefingPendingIdentity, BriefingRefreshSource, BriefingSegmentUsage,
    ComposedBriefingSegment, PlannedNewsStoryGroup, PreparedBriefingRefresh,
    briefing_prompt_version,
};
use newsly_providers::BriefingCompositionSource;

use super::super::normalize::normalize_passage;
use super::super::planning::cluster_news_story_groups;
use super::super::{EMBEDDING_PROVIDER, nonempty, split_model_spec};
use super::diagnostics::normalization_rejection_code;
use super::{
    BriefingComposer, BriefingRefreshExecutionError, BriefingRefreshWorkerServices, ComposedUnit,
    CompositionContext, CompositionUnit, CompositionUnitKind, composition_fingerprint,
    composition_request,
};

pub(super) async fn build_story_groups(
    services: &BriefingRefreshWorkerServices,
    prepared: &PreparedBriefingRefresh,
    preloaded_vectors: &HashMap<i64, Vec<f64>>,
) -> (Vec<PlannedNewsStoryGroup>, Vec<BriefingEmbeddingUsage>) {
    let mut planned_groups = Vec::new();
    let mut embedding_usage = Vec::new();
    for batch in &prepared.news_group_batches {
        let clustered = cluster_news_story_groups(
            &services.pool,
            &services.gateway,
            &batch.sources,
            &batch.existing_story_groups,
            preloaded_vectors,
            services.config.event_similarity,
            services.config.embedding_batch_size,
        )
        .await;
        embedding_usage.extend(clustered.embedding_batches.into_iter().map(|batch| {
            BriefingEmbeddingUsage {
                provider: EMBEDDING_PROVIDER.to_owned(),
                model: batch.model,
                provider_response_id: batch.provider_response_id,
                usage: batch.usage,
            }
        }));
        let pending_by_source: HashMap<String, BriefingPendingIdentity> = batch
            .pending_rows
            .iter()
            .map(|pending| {
                (
                    format!("{}:{}", pending.source_kind, pending.source_id),
                    pending.clone(),
                )
            })
            .collect();
        for clustered_group in clustered.groups {
            let mut pending_rows = Vec::new();
            let mut source_keys = Vec::with_capacity(clustered_group.members.len());
            let mut narration_parts = Vec::with_capacity(clustered_group.members.len());
            let mut seen_keys = std::collections::HashSet::new();
            for source in clustered_group.members {
                if !seen_keys.insert(source.source_key.clone()) {
                    continue;
                }
                if let Some(pending) = pending_by_source.get(&source.source_key) {
                    pending_rows.push(pending.clone());
                }
                source_keys.push(source.source_key);
                let summary_piece = source
                    .summary
                    .as_deref()
                    .map(str::trim)
                    .filter(|value| !value.is_empty())
                    .map_or_else(
                        || source.title.clone(),
                        |summary| format!("{}. {}", source.title, summary),
                    );
                narration_parts.push(summary_piece);
            }
            if !pending_rows.is_empty() {
                let narration_text = if narration_parts.is_empty() {
                    "News story".to_owned()
                } else {
                    narration_parts.join("\n\n")
                };
                planned_groups.push(PlannedNewsStoryGroup {
                    lens: batch.lens.clone(),
                    merge_target_segment_id: clustered_group.merge_target_segment_id,
                    pending_rows,
                    source_keys,
                    narration_text,
                });
            }
        }
    }
    (planned_groups, embedding_usage)
}

pub(super) async fn composition_is_ready(
    model: &str,
    unit: &CompositionUnit,
    context: CompositionContext<'_>,
) -> Result<bool, BriefingRefreshExecutionError> {
    let fingerprint = composition_fingerprint(model, &composition_request(unit));
    Ok(
        !newsly_db::briefing_attempts::cooling_down(context.pool, context.user_id, &fingerprint)
            .await?,
    )
}

pub(super) async fn compose_unit(
    gateway: &impl BriefingComposer,
    unit: CompositionUnit,
    max_attempts: usize,
    context: CompositionContext<'_>,
) -> Result<ComposedUnit, BriefingRefreshExecutionError> {
    let request = composition_request(&unit);
    let fingerprint = composition_fingerprint(gateway.model_spec(), &request);
    if newsly_db::briefing_attempts::cooling_down(context.pool, context.user_id, &fingerprint)
        .await?
    {
        return Err(BriefingRefreshExecutionError::Composition {
            lens_key: unit.lens.key,
            attempts: 0,
            message: "unchanged input is cooling down for 24 hours".to_owned(),
        });
    }
    let mut feedback = None;
    for attempt in 1..=max_attempts {
        let attempt_id = uuid::Uuid::new_v4();
        let provider_started = std::time::Instant::now();
        let generated = gateway.compose(&request, feedback.as_deref()).await;
        tracing::info!(
            task_id = context.task_id,
            user_id = context.user_id,
            lens_key = %unit.lens.key,
            attempt,
            elapsed_ms = provider_started.elapsed().as_millis(),
            source_count = request.sources.len(),
            provider_succeeded = generated.is_ok(),
            "Briefing composition provider attempt completed"
        );
        let generated = match generated {
            Ok(generated) => generated,
            Err(error) => {
                let retryable = error.retryable();
                tracing::warn!(
                    task_id = context.task_id,
                    user_id = context.user_id,
                    lens_key = %unit.lens.key,
                    attempt,
                    stage = "provider",
                    accepted = false,
                    reason_code = error.reason_code(),
                    retryable,
                    "Briefing composition attempt rejected"
                );
                let (provider, model) = split_model_spec(gateway.model_spec());
                let observed = error.observed_usage().map(|usage| BriefingSegmentUsage {
                    provider: provider.to_owned(),
                    model: model.to_owned(),
                    provider_response_id: None,
                    usage: usage.clone(),
                    operation: "briefing.compose_window.observed".to_owned(),
                });
                newsly_db::briefing_attempts::record_attempt(
                    context.pool,
                    context.task_id,
                    context.user_id,
                    context.fence,
                    attempt_id,
                    &fingerprint,
                    if retryable {
                        "transport_usage_unknown"
                    } else if observed.is_some() {
                        "rejected"
                    } else {
                        "rejected_usage_unknown"
                    },
                    observed.as_ref(),
                    !retryable && attempt == max_attempts,
                )
                .await?;
                if retryable {
                    return Err(BriefingRefreshExecutionError::Transport(error.to_string()));
                }
                feedback = Some(error.to_string());
                continue;
            }
        };
        let (provider, fallback_model) = split_model_spec(gateway.model_spec());
        let model = nonempty(&generated.model)
            .unwrap_or(fallback_model)
            .to_owned();
        let usage = BriefingSegmentUsage {
            provider: provider.to_owned(),
            model,
            provider_response_id: generated.provider_response_id,
            usage: generated.usage,
            operation: "briefing.compose_window.observed".to_owned(),
        };
        let mut rejection = None;
        let normalized = generated
            .passage
            .map_err(|error| {
                rejection = Some(("layout", error.code()));
                error.to_string()
            })
            .and_then(|markdown| {
                normalize_passage(&markdown, &unit.window.sources, &unit.lens.tier).map_err(
                    |error| {
                        rejection = Some(("normalization", normalization_rejection_code(&error)));
                        error.to_string()
                    },
                )
            });
        if let Some((stage, reason_code)) = rejection {
            tracing::warn!(
                task_id = context.task_id,
                user_id = context.user_id,
                lens_key = %unit.lens.key,
                attempt,
                stage,
                accepted = false,
                reason_code,
                "Briefing composition attempt rejected"
            );
        } else {
            tracing::info!(
                task_id = context.task_id,
                user_id = context.user_id,
                lens_key = %unit.lens.key,
                attempt,
                accepted = true,
                "Briefing composition layout accepted"
            );
        }
        newsly_db::briefing_attempts::record_attempt(
            context.pool,
            context.task_id,
            context.user_id,
            context.fence,
            attempt_id,
            &fingerprint,
            if normalized.is_ok() {
                "accepted"
            } else {
                "rejected"
            },
            Some(&usage),
            normalized.is_err() && attempt == max_attempts,
        )
        .await?;
        let normalized = match normalized {
            Ok(normalized) => normalized,
            Err(error) => {
                feedback = Some(error);
                continue;
            }
        };
        if matches!(
            &unit.kind,
            CompositionUnitKind::Compaction { .. }
                | CompositionUnitKind::NewsRoundupCompaction { .. }
        ) {
            tracing::warn!(
                lens_key = unit.lens.key,
                warnings = ?["compaction_segment"],
                "briefing composition completed with warnings"
            );
        }
        let prompt_version = briefing_prompt_version(&unit.lens.tier).to_owned();
        return Ok(ComposedUnit {
            ordinal: unit.ordinal,
            kind: unit.kind,
            segment: ComposedBriefingSegment {
                lens: unit.lens,
                blocks: normalized.blocks,
                interest_score: generated.interest_score,
                markdown_raw: normalized.markdown_raw,
                narration_text: normalized.narration_text,
                source_keys: unit
                    .window
                    .sources
                    .iter()
                    .map(|source| source.source_key.clone())
                    .collect(),
                event_groups: unit.window.event_groups,
                model: gateway.model_spec().to_owned(),
                prompt_version,
            },
        });
    }
    Err(BriefingRefreshExecutionError::Composition {
        lens_key: unit.lens.key,
        attempts: max_attempts,
        message: feedback.unwrap_or_else(|| "composition attempt budget was empty".to_owned()),
    })
}

pub(super) fn composition_source(source: &BriefingRefreshSource) -> BriefingCompositionSource {
    BriefingCompositionSource {
        source_key: source.source_key.clone(),
        kind: source.kind.clone(),
        id: source.id,
        title: source.title.clone(),
        source_name: source.source_name.clone(),
        summary: source.summary.clone(),
        key_points: source.key_points.clone(),
        url: source.url.clone(),
        image_url: source.image_url.clone(),
        thumbnail_url: source.thumbnail_url.clone(),
        published_at: source.published_at.map(|value| value.to_rfc3339()),
        briefing_context: source.briefing_context.clone(),
    }
}
