use std::collections::{BTreeSet, HashMap};
use std::sync::LazyLock;
use std::time::Instant;

use chrono::{DateTime, Utc};
use newsly_db::{
    BRIEFING_STORY_GROUP_MERGE_WINDOW_SECONDS, BriefingExistingStoryGroup, BriefingRefreshSource,
    BriefingStoryGroupRef, news_lens_embeddings,
};
use newsly_providers::{BriefingCompositionGateway, BriefingEmbeddingBatch};
use regex::Regex;
use sqlx::PgPool;
use tracing::Instrument;

const MATCH_STOPWORDS: [&str; 20] = [
    "about", "after", "against", "along", "also", "amid", "been", "between", "from", "have",
    "into", "more", "news", "over", "that", "their", "them", "they", "this", "with",
];
static MATCH_TOKEN_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"[a-z0-9]{3,}").expect("Briefing match-token regex must compile"));

#[derive(Debug, Clone, PartialEq)]
pub(super) struct PlannedBriefingWindow {
    pub sources: Vec<BriefingRefreshSource>,
    pub event_groups: Vec<Vec<String>>,
}

#[derive(Debug, Clone, PartialEq)]
pub(super) struct PlannedBriefingWindows {
    pub windows: Vec<PlannedBriefingWindow>,
    pub embedding_batches: Vec<BriefingEmbeddingBatch>,
}

#[derive(Debug, Clone, PartialEq)]
pub(super) struct ClusteredStoryGroup {
    pub merge_target_segment_id: Option<i64>,
    pub members: Vec<BriefingRefreshSource>,
}

#[derive(Debug, Clone, PartialEq)]
pub(super) struct ClusteredNewsStoryGroups {
    pub groups: Vec<ClusteredStoryGroup>,
    pub embedding_batches: Vec<BriefingEmbeddingBatch>,
}

#[derive(Debug, Clone, PartialEq)]
pub(super) struct PackedRoundupWindow {
    pub story_segment_ids: Vec<i64>,
    pub window: PlannedBriefingWindow,
}

/// Stage 1 clustering: groups lens-assigned pending News sources against recent active
/// story groups (last 72h) and within the current batch, reusing vectors already loaded
/// during category routing before touching Postgres or the provider.
pub(super) async fn cluster_news_story_groups(
    pool: &PgPool,
    gateway: &BriefingCompositionGateway,
    sources: &[BriefingRefreshSource],
    existing_groups: &[BriefingExistingStoryGroup],
    preloaded_vectors: &HashMap<i64, Vec<f64>>,
    event_similarity: f64,
    embedding_batch_size: usize,
) -> ClusteredNewsStoryGroups {
    if sources.is_empty() {
        return ClusteredNewsStoryGroups {
            groups: Vec::new(),
            embedding_batches: Vec::new(),
        };
    }
    if sources.len() == 1 && existing_groups.is_empty() {
        return ClusteredNewsStoryGroups {
            groups: vec![ClusteredStoryGroup {
                merge_target_segment_id: None,
                members: vec![sources[0].clone()],
            }],
            embedding_batches: Vec::new(),
        };
    }
    let mut vectors_by_id: HashMap<i64, Vec<f64>> = HashMap::new();
    let mut missing_cache_sources: Vec<BriefingRefreshSource> = Vec::new();
    let mut seen_missing = BTreeSet::new();
    for source in existing_groups
        .iter()
        .flat_map(|group| group.sources.iter())
        .chain(sources.iter())
    {
        if let Some(vector) = preloaded_vectors.get(&source.id) {
            vectors_by_id.insert(source.id, vector.clone());
        } else if seen_missing.insert(source.id) {
            missing_cache_sources.push(source.clone());
        }
    }
    if !missing_cache_sources.is_empty()
        && let Ok(loaded) =
            cached_news_vectors(pool, &missing_cache_sources, gateway.embedding_model()).await
    {
        for (source, vector) in missing_cache_sources.into_iter().zip(loaded) {
            if let Some(vector) = vector {
                vectors_by_id.insert(source.id, vector);
            }
        }
    }
    let mut pending_cached: Vec<Option<Vec<f64>>> = sources
        .iter()
        .map(|source| vectors_by_id.get(&source.id).cloned())
        .collect();
    let mut embedding_batches = Vec::new();
    let missing_pending: Vec<usize> = pending_cached
        .iter()
        .enumerate()
        .filter_map(|(idx, vector)| vector.is_none().then_some(idx))
        .collect();
    for indices in missing_pending.chunks(embedding_batch_size.clamp(1, 128)) {
        let texts: Vec<String> = indices
            .iter()
            .map(|index| sources[*index].embedding_text())
            .collect();
        match gateway.embed(&texts).await {
            Ok(batch) => {
                let valid_shape = batch.vectors.len() == indices.len();
                if valid_shape {
                    for (index, vector) in indices.iter().zip(&batch.vectors) {
                        pending_cached[*index] = Some(vector.clone());
                    }
                }
                embedding_batches.push(batch);
                if !valid_shape {
                    pending_cached.clear();
                    break;
                }
            }
            Err(error) => {
                tracing::warn!(
                    source_count = sources.len(),
                    error = %error,
                    "Briefing story-group embeddings failed; preserving arrival order"
                );
                pending_cached.clear();
                break;
            }
        }
    }
    let pending_vectors: Vec<Vec<f64>> = pending_cached.into_iter().flatten().collect();
    let groups = cluster_story_groups_with_vectors(
        sources,
        &pending_vectors,
        existing_groups,
        &vectors_by_id,
        event_similarity,
        BRIEFING_STORY_GROUP_MERGE_WINDOW_SECONDS,
    );
    ClusteredNewsStoryGroups {
        groups,
        embedding_batches,
    }
}

struct MutableStoryCluster {
    target_segment_id: Option<i64>,
    members: Vec<BriefingRefreshSource>,
    vectors: Vec<Vec<f64>>,
    centroid: Vec<f64>,
    tokens: BTreeSet<String>,
    last_timestamp: Option<DateTime<Utc>>,
    has_new_members: bool,
}

pub(super) fn cluster_story_groups_with_vectors(
    sources: &[BriefingRefreshSource],
    pending_vectors: &[Vec<f64>],
    existing_groups: &[BriefingExistingStoryGroup],
    existing_vectors: &HashMap<i64, Vec<f64>>,
    event_similarity: f64,
    merge_window_seconds: i64,
) -> Vec<ClusteredStoryGroup> {
    if sources.is_empty() {
        return Vec::new();
    }
    if pending_vectors.len() != sources.len() || !dimensions_match(pending_vectors) {
        return sources
            .iter()
            .cloned()
            .map(|source| ClusteredStoryGroup {
                merge_target_segment_id: None,
                members: vec![source],
            })
            .collect();
    }
    let expected_dims = pending_vectors[0].len();
    let mut clusters: Vec<MutableStoryCluster> = Vec::new();
    for existing in existing_groups {
        let vecs: Vec<Vec<f64>> = existing
            .sources
            .iter()
            .filter_map(|source| existing_vectors.get(&source.id))
            .filter(|vec| vec.len() == expected_dims && vec.iter().all(|v| v.is_finite()))
            .map(|vec| normalize_vector(vec))
            .collect();
        if vecs.is_empty() {
            continue;
        }
        let centroid = normalized_mean_slice(&vecs);
        let mut tokens = BTreeSet::new();
        for source in &existing.sources {
            tokens.extend(match_tokens(&source.title));
        }
        let last_timestamp = existing
            .sources
            .iter()
            .filter_map(|source| source.published_at)
            .max();
        clusters.push(MutableStoryCluster {
            target_segment_id: Some(existing.segment_id),
            members: existing.sources.clone(),
            vectors: vecs,
            centroid,
            tokens,
            last_timestamp,
            has_new_members: false,
        });
    }
    let mut order: Vec<usize> = (0..sources.len()).collect();
    order.sort_by(|&left, &right| {
        sources[left]
            .published_at
            .cmp(&sources[right].published_at)
            .then(sources[left].id.cmp(&sources[right].id))
    });
    for idx in order {
        let source = &sources[idx];
        let vec = normalize_vector(&pending_vectors[idx]);
        let tokens = match_tokens(&source.title);
        let best = clusters
            .iter()
            .enumerate()
            .filter(|(_, cluster)| {
                within_merge_window(
                    source.published_at,
                    cluster.last_timestamp,
                    merge_window_seconds,
                )
            })
            .map(|(cluster_idx, cluster)| (cluster_idx, dot(&vec, &cluster.centroid)))
            .max_by(|left, right| left.1.total_cmp(&right.1));
        if let Some((cluster_idx, score)) = best
            && score >= event_similarity
            && !tokens.is_disjoint(&clusters[cluster_idx].tokens)
        {
            let cluster = &mut clusters[cluster_idx];
            cluster.members.push(source.clone());
            cluster.vectors.push(vec);
            cluster.centroid = normalized_mean_slice(&cluster.vectors);
            cluster.tokens.extend(tokens);
            cluster.last_timestamp = max_timestamp(cluster.last_timestamp, source.published_at);
            cluster.has_new_members = true;
            continue;
        }
        clusters.push(MutableStoryCluster {
            target_segment_id: None,
            members: vec![source.clone()],
            vectors: vec![vec.clone()],
            centroid: vec,
            tokens,
            last_timestamp: source.published_at,
            has_new_members: true,
        });
    }
    clusters
        .into_iter()
        .filter(|cluster| cluster.has_new_members)
        .map(|mut cluster| {
            cluster.members.sort_by(|left, right| {
                right
                    .published_at
                    .cmp(&left.published_at)
                    .then(right.id.cmp(&left.id))
            });
            ClusteredStoryGroup {
                merge_target_segment_id: cluster.target_segment_id,
                members: cluster.members,
            }
        })
        .collect()
}

fn within_merge_window(
    left: Option<DateTime<Utc>>,
    right: Option<DateTime<Utc>>,
    window_seconds: i64,
) -> bool {
    match (left, right) {
        (Some(a), Some(b)) => (a - b).num_seconds().abs() <= window_seconds,
        _ => true,
    }
}

fn max_timestamp(
    left: Option<DateTime<Utc>>,
    right: Option<DateTime<Utc>>,
) -> Option<DateTime<Utc>> {
    match (left, right) {
        (Some(a), Some(b)) => Some(a.max(b)),
        (Some(a), None) => Some(a),
        (None, Some(b)) => Some(b),
        (None, None) => None,
    }
}

fn normalize_vector(vector: &[f64]) -> Vec<f64> {
    let norm = vector.iter().map(|v| v * v).sum::<f64>().sqrt();
    if norm > 1e-12 {
        vector.iter().map(|v| v / norm).collect()
    } else {
        vector.to_vec()
    }
}

fn normalized_mean_slice(vectors: &[Vec<f64>]) -> Vec<f64> {
    let indices: Vec<usize> = (0..vectors.len()).collect();
    normalized_mean(&indices, vectors)
}

/// Stage 2 window packing: partitions already-clustered durable story groups into balanced
/// prose-roundup windows without re-embedding or re-clustering.
pub(super) fn pack_story_group_windows(
    story_groups: &[BriefingStoryGroupRef],
    sources: &[BriefingRefreshSource],
    news_window_max: usize,
) -> Vec<PackedRoundupWindow> {
    if story_groups.is_empty() {
        return Vec::new();
    }
    let sources_by_key: HashMap<&str, &BriefingRefreshSource> = sources
        .iter()
        .map(|source| (source.source_key.as_str(), source))
        .collect();
    let indexed: Vec<Vec<usize>> = (0..story_groups.len()).map(|idx| vec![idx]).collect();
    balance_event_windows(&indexed, news_window_max.max(1))
        .into_iter()
        .filter_map(|window_indices| {
            let mut story_segment_ids = Vec::new();
            let mut event_groups = Vec::new();
            let mut window_sources = Vec::new();
            let mut seen_keys = BTreeSet::new();
            for group_idx in window_indices.into_iter().flatten() {
                let group = &story_groups[group_idx];
                let mut valid_keys = Vec::new();
                for key in &group.source_keys {
                    if let Some(source) = sources_by_key.get(key.as_str()) {
                        valid_keys.push(key.clone());
                        if seen_keys.insert(key.clone()) {
                            window_sources.push((*source).clone());
                        }
                    }
                }
                if !valid_keys.is_empty() {
                    story_segment_ids.push(group.segment_id);
                    event_groups.push(valid_keys);
                }
            }
            (!story_segment_ids.is_empty()).then_some(PackedRoundupWindow {
                story_segment_ids,
                window: PlannedBriefingWindow {
                    sources: window_sources,
                    event_groups,
                },
            })
        })
        .collect()
}

pub(super) async fn plan_windows(
    pool: &PgPool,
    gateway: &BriefingCompositionGateway,
    sources: &[BriefingRefreshSource],
    tier: &str,
    news_window_max: usize,
    event_similarity: f64,
    embedding_batch_size: usize,
) -> PlannedBriefingWindows {
    let cached = if tier == "news" && sources.len() > 1 {
        match cached_news_vectors(pool, sources, gateway.embedding_model()).await {
            Ok(vectors) => vectors,
            Err(error) => {
                tracing::warn!(source_count = sources.len(), error = %error,
                    "Briefing event embedding cache unavailable; requesting missing vectors");
                vec![None; sources.len()]
            }
        }
    } else {
        vec![None; sources.len()]
    };
    plan_windows_with_embeddings(
        sources,
        tier,
        news_window_max,
        event_similarity,
        embedding_batch_size,
        cached,
        |texts| async move { gateway.embed(&texts).await },
    )
    .await
}

// The cache owns model, exact-input, encoder, and vector validation. No connection
// remains checked out during external requests.
async fn cached_news_vectors(
    pool: &PgPool,
    sources: &[BriefingRefreshSource],
    model: &str,
) -> Result<Vec<Option<Vec<f64>>>, sqlx::Error> {
    let started = Instant::now();
    let work = async {
        let (positions, keys): (Vec<_>, Vec<_>) = sources
            .iter()
            .enumerate()
            .filter(|(_, source)| source.kind == "news")
            .map(|(position, source)| {
                let hash = news_lens_embeddings::input_hash(&source.embedding_text());
                (position, (source.id, hash))
            })
            .unzip();
        let mut vectors = vec![None; sources.len()];
        if !keys.is_empty() {
            let mut connection = pool.acquire().await?;
            let loaded = news_lens_embeddings::load_many(&mut connection, &keys, model).await?;
            for (position, vector) in positions.into_iter().zip(loaded) {
                vectors[position] = vector;
            }
        }
        Ok::<_, sqlx::Error>(vectors)
    };
    let result = work
        .instrument(tracing::info_span!(
            "briefing_event_cache_load",
            source_count = sources.len(),
            model
        ))
        .await;
    tracing::info!(
        stage = "briefing_event_cache_load",
        source_count = sources.len(),
        cache_hits = result
            .as_ref()
            .map_or(0, |vectors| vectors.iter().filter(|v| v.is_some()).count()),
        elapsed_ms = started.elapsed().as_millis(),
        succeeded = result.is_ok(),
        "Briefing event planning timing"
    );
    result
}

async fn plan_windows_with_embeddings<F, Fut, E>(
    sources: &[BriefingRefreshSource],
    tier: &str,
    news_window_max: usize,
    event_similarity: f64,
    embedding_batch_size: usize,
    mut cached: Vec<Option<Vec<f64>>>,
    embed: F,
) -> PlannedBriefingWindows
where
    F: Fn(Vec<String>) -> Fut,
    Fut: std::future::Future<Output = Result<BriefingEmbeddingBatch, E>>,
    E: std::fmt::Display,
{
    if sources.is_empty() {
        return PlannedBriefingWindows {
            windows: Vec::new(),
            embedding_batches: Vec::new(),
        };
    }
    if tier != "news" {
        return PlannedBriefingWindows {
            windows: sources
                .iter()
                .cloned()
                .map(|source| PlannedBriefingWindow {
                    event_groups: vec![vec![source.source_key.clone()]],
                    sources: vec![source],
                })
                .collect(),
            embedding_batches: Vec::new(),
        };
    }
    if cached.len() != sources.len() {
        cached = vec![None; sources.len()];
    }
    let mut embedding_batches = Vec::new();
    if sources.len() > 1 {
        let missing: Vec<_> = cached
            .iter()
            .enumerate()
            .filter_map(|(i, v)| v.is_none().then_some(i))
            .collect();
        for indices in missing.chunks(embedding_batch_size.clamp(1, 128)) {
            let texts = indices
                .iter()
                .map(|index| sources[*index].embedding_text())
                .collect();
            let started = Instant::now();
            let result = embed(texts)
                .instrument(tracing::info_span!(
                    "briefing_event_embedding_request",
                    source_count = indices.len()
                ))
                .await;
            tracing::info!(
                stage = "briefing_event_embedding_request",
                source_count = indices.len(),
                elapsed_ms = started.elapsed().as_millis(),
                succeeded = result.is_ok(),
                "Briefing event planning timing"
            );
            match result {
                Ok(batch) => {
                    let valid_shape = batch.vectors.len() == indices.len();
                    if valid_shape {
                        for (index, vector) in indices.iter().zip(&batch.vectors) {
                            cached[*index] = Some(vector.clone());
                        }
                    }
                    // Only fresh provider calls carry usage, including an invalid result.
                    embedding_batches.push(batch);
                    if !valid_shape {
                        cached.clear();
                        break;
                    }
                }
                Err(error) => {
                    tracing::warn!(source_count=sources.len(), error=%error,
                        "Briefing event embeddings failed; preserving source arrival order");
                    cached.clear();
                    break;
                }
            }
        }
    }
    let vectors: Vec<_> = cached.into_iter().flatten().collect();
    let events = if vectors.len() == sources.len() && dimensions_match(&vectors) {
        group_news_sources(sources, &vectors, event_similarity)
    } else {
        (0..sources.len()).map(|index| vec![index]).collect()
    };
    let event_windows = balance_event_windows(&events, news_window_max.max(1));
    let windows = event_windows
        .into_iter()
        .map(|events| {
            let event_groups = events
                .iter()
                .map(|event| {
                    event
                        .iter()
                        .map(|index| sources[*index].source_key.clone())
                        .collect::<Vec<_>>()
                })
                .collect::<Vec<_>>();
            let sources = events
                .into_iter()
                .flatten()
                .map(|index| sources[index].clone())
                .collect();
            PlannedBriefingWindow {
                sources,
                event_groups,
            }
        })
        .collect();
    PlannedBriefingWindows {
        windows,
        embedding_batches,
    }
}

fn group_news_sources(
    sources: &[BriefingRefreshSource],
    vectors: &[Vec<f64>],
    threshold: f64,
) -> Vec<Vec<usize>> {
    let token_sets = sources
        .iter()
        .map(|source| match_tokens(&source.title))
        .collect::<Vec<_>>();
    let mut events: Vec<Vec<usize>> = Vec::new();
    let mut centroids: Vec<Vec<f64>> = Vec::new();
    let mut event_tokens: Vec<BTreeSet<String>> = Vec::new();
    for (index, vector) in vectors.iter().enumerate() {
        let best = centroids
            .iter()
            .enumerate()
            .map(|(event_index, centroid)| (event_index, dot(vector, centroid)))
            .max_by(|left, right| left.1.total_cmp(&right.1));
        if let Some((event_index, score)) = best
            && score >= threshold
            && !token_sets[index].is_disjoint(&event_tokens[event_index])
        {
            events[event_index].push(index);
            centroids[event_index] = normalized_mean(&events[event_index], vectors);
            event_tokens[event_index].extend(token_sets[index].iter().cloned());
            continue;
        }
        events.push(vec![index]);
        centroids.push(vector.clone());
        event_tokens.push(token_sets[index].clone());
    }
    events
}

fn balance_event_windows(events: &[Vec<usize>], max_events: usize) -> Vec<Vec<Vec<usize>>> {
    if events.is_empty() {
        return Vec::new();
    }
    let window_count = events.len().div_ceil(max_events.max(1));
    let base_size = events.len() / window_count;
    let larger_windows = events.len() % window_count;
    let mut windows = Vec::with_capacity(window_count);
    let mut cursor = 0_usize;
    for window_index in 0..window_count {
        let size = base_size + usize::from(window_index < larger_windows);
        windows.push(events[cursor..cursor + size].to_vec());
        cursor += size;
    }
    windows
}

fn match_tokens(text: &str) -> BTreeSet<String> {
    MATCH_TOKEN_RE
        .find_iter(&text.to_ascii_lowercase())
        .filter_map(|matched| {
            let token = normalize_match_token(matched.as_str());
            (!token.is_empty() && !MATCH_STOPWORDS.contains(&token.as_str())).then_some(token)
        })
        .collect()
}

fn normalize_match_token(token: &str) -> String {
    let mut normalized = token.to_owned();
    if normalized.ends_with("ing") && normalized.len() > 6 {
        normalized.truncate(normalized.len() - 3);
    } else if (normalized.ends_with("ed") && normalized.len() > 5)
        || (normalized.ends_with("es") && normalized.len() > 5)
    {
        normalized.truncate(normalized.len() - 2);
    } else if normalized.ends_with('s') && normalized.len() > 4 {
        normalized.truncate(normalized.len() - 1);
    }
    normalized
}

fn dimensions_match(vectors: &[Vec<f64>]) -> bool {
    let Some(first) = vectors.first() else {
        return true;
    };
    !first.is_empty()
        && vectors.iter().all(|vector| {
            vector.len() == first.len() && vector.iter().all(|value| value.is_finite())
        })
}

fn dot(left: &[f64], right: &[f64]) -> f64 {
    left.iter()
        .zip(right)
        .map(|(left, right)| left * right)
        .sum()
}

fn normalized_mean(indexes: &[usize], vectors: &[Vec<f64>]) -> Vec<f64> {
    let dimensions = vectors.first().map_or(0, Vec::len);
    let mut centroid = vec![0.0; dimensions];
    for index in indexes {
        for (target, value) in centroid.iter_mut().zip(&vectors[*index]) {
            *target += value;
        }
    }
    let member_count = u32::try_from(indexes.len()).unwrap_or(u32::MAX);
    let scale = 1.0 / f64::from(member_count);
    for value in &mut centroid {
        *value *= scale;
    }
    let norm = centroid
        .iter()
        .map(|value| value * value)
        .sum::<f64>()
        .sqrt();
    if norm > 1e-12 {
        for value in &mut centroid {
            *value /= norm;
        }
    }
    centroid
}

#[cfg(test)]
mod tests;
