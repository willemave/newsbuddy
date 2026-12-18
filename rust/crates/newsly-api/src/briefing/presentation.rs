use newsly_contracts::{
    AudioEpisodeStatus, BriefingFirstRunPhase, BriefingFirstRunProgress,
    BriefingFirstRunSourceOutcome, BriefingFirstRunSourceProgress, BriefingNarrationResponse,
    BriefingNarrationScope, BriefingSegmentKind, ReadingExperience,
};
use newsly_db::{AudioEpisodeProjection, BriefingFirstRunProjection};
use newsly_domain::{BriefingNarrationMetadata, NarrationScope};
use serde::Deserialize;
use serde_json::Value;

use super::clean_text;
use crate::audio_episode_presentation::present_audio_episode;
use crate::error::ApiError;
use crate::write_support::internal_error;

pub(super) fn present_narration(
    mut episodes: Vec<AudioEpisodeProjection>,
    request_id: &str,
) -> Result<BriefingNarrationResponse, ApiError> {
    episodes.sort_by_key(|episode| (episode.chapter_index.unwrap_or(0), episode.id));
    let first = episodes
        .first()
        .ok_or_else(|| internal_error("Briefing narration has no chapters", request_id))?;
    let snapshot = first
        .source_snapshot
        .as_object()
        .ok_or_else(|| internal_error("Briefing narration metadata is incomplete", request_id))?;
    let group_id = first
        .episode_group_id
        .as_deref()
        .and_then(clean_text)
        .ok_or_else(|| internal_error("Briefing narration group is missing", request_id))?;
    let lens_key = snapshot
        .get("lens_key")
        .and_then(Value::as_str)
        .and_then(clean_text)
        .ok_or_else(|| internal_error("Briefing narration lens is missing", request_id))?;
    let lens_title = snapshot
        .get("lens_title")
        .and_then(Value::as_str)
        .and_then(clean_text)
        .unwrap_or_else(|| "Briefing".to_owned());
    let metadata = BriefingNarrationMetadata::deserialize(snapshot)
        .map_err(|error| internal_error(error, request_id))?;
    metadata
        .style()
        .map_err(|error| internal_error(error, request_id))?;
    let scope = metadata.scope.map(|scope| match scope {
        NarrationScope::Lens => BriefingNarrationScope::Lens,
        NarrationScope::ArticleTier => BriefingNarrationScope::ArticleTier,
        NarrationScope::PodcastTier => BriefingNarrationScope::PodcastTier,
        NarrationScope::NewsProgram => BriefingNarrationScope::NewsProgram,
    });
    let first_status = AudioEpisodeStatus::try_from(first.status.as_str())
        .map_err(|error| internal_error(error, request_id))?;
    let statuses = episodes
        .iter()
        .map(|episode| {
            AudioEpisodeStatus::try_from(episode.status.as_str())
                .map_err(|error| internal_error(error, request_id))
        })
        .collect::<Result<Vec<_>, _>>()?;
    let playable = first_status == AudioEpisodeStatus::Completed;
    let status = if statuses
        .iter()
        .all(|status| *status == AudioEpisodeStatus::Completed)
    {
        AudioEpisodeStatus::Completed
    } else if first_status == AudioEpisodeStatus::Failed {
        AudioEpisodeStatus::Failed
    } else if playable || statuses.contains(&AudioEpisodeStatus::Processing) {
        AudioEpisodeStatus::Processing
    } else {
        AudioEpisodeStatus::Pending
    };
    let duration_seconds = episodes
        .iter()
        .map(|episode| episode.duration_seconds.unwrap_or(0).max(0))
        .fold(0_i32, i32::saturating_add);
    let chapters = episodes
        .into_iter()
        .map(|episode| present_audio_episode(episode, request_id))
        .collect::<Result<Vec<_>, _>>()?;
    Ok(BriefingNarrationResponse {
        episode_group_id: group_id,
        lens_key,
        scope,
        title: if scope == Some(BriefingNarrationScope::Lens) {
            lens_title
        } else {
            format!("{lens_title} briefing")
        },
        status,
        playable,
        duration_seconds,
        chapters,
    })
}

pub(super) fn present_first_run(
    run: &BriefingFirstRunProjection,
    ready_category_keys: Vec<String>,
) -> BriefingFirstRunProgress {
    let connected_source_count = run.sources.len();
    let mut completed_sources = Vec::new();
    let mut pending = run
        .sources
        .iter()
        .filter(|source| !matches!(source.status.as_str(), "processed" | "unavailable"))
        .collect::<Vec<_>>();
    pending.sort_by_key(|source| source.position);
    for source in &run.sources {
        let outcome = match source.status.as_str() {
            "processed" => Some(BriefingFirstRunSourceOutcome::Processed),
            "unavailable" => Some(BriefingFirstRunSourceOutcome::Unavailable),
            _ => None,
        };
        if let Some(outcome) = outcome {
            completed_sources.push(BriefingFirstRunSourceProgress {
                display_name: source.display_name.clone(),
                processed_item_count: source.processed_item_count.max(0),
                outcome,
            });
        }
    }
    let all_done = completed_sources.len() == connected_source_count
        && run
            .tiers
            .iter()
            .all(|tier| tier.processing == 0 && tier.pending_sources == 0);
    let phase = if all_done && !run.pending_news {
        BriefingFirstRunPhase::Ready
    } else if all_done {
        BriefingFirstRunPhase::WaitingForContent
    } else {
        BriefingFirstRunPhase::Active
    };
    BriefingFirstRunProgress {
        run_id: run.run_id,
        revision: run.revision,
        phase,
        connected_source_count,
        completed_sources,
        active_sources: pending
            .iter()
            .take(2)
            .map(|source| source.display_name.clone())
            .collect(),
        queued_sources: pending
            .iter()
            .skip(2)
            .map(|source| source.display_name.clone())
            .collect(),
        ready_category_keys,
        tiers: run
            .tiers
            .iter()
            .map(|tier| newsly_contracts::BriefingFirstRunTierProgress {
                tier: tier.tier.clone(),
                source_names: tier.source_names.clone(),
                discovered: tier.discovered,
                ready: tier.ready,
                processing: tier.processing,
                failed: tier.failed,
                skipped: tier.skipped,
                source_count: tier.source_count,
                pending_sources: tier.pending_sources,
                unavailable_sources: tier.unavailable_sources,
            })
            .collect(),
    }
}

pub(super) fn parse_reading_experience(value: &str) -> ReadingExperience {
    if value == "briefing" {
        ReadingExperience::Briefing
    } else {
        ReadingExperience::Stories
    }
}

pub(super) const fn reading_experience_str(value: ReadingExperience) -> &'static str {
    match value {
        ReadingExperience::Stories => "stories",
        ReadingExperience::Briefing => "briefing",
    }
}

pub(super) fn parse_segment_kind(value: &str) -> BriefingSegmentKind {
    match value {
        "story_group" => BriefingSegmentKind::StoryGroup,
        "prose_roundup" => BriefingSegmentKind::ProseRoundup,
        _ => BriefingSegmentKind::Card,
    }
}

pub(super) fn briefing_etag(
    user_id: i64,
    version: i32,
    run_id: i64,
    revision: i32,
    reading_experience: &str,
) -> String {
    let hex = newsly_domain::sha256_hex(
        format!("briefing:{user_id}:v{version}:o{run_id}.{revision}:re:{reading_experience}")
            .as_bytes(),
    );
    format!("W/\"{}\"", &hex[..24])
}
