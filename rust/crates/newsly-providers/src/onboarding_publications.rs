//! Ground publication choices in the publisher's feed before the single selection call.
use std::collections::{HashMap, HashSet};
use std::time::Duration;

use futures_util::{StreamExt, stream};
use newsly_extraction::PublicUrl;
use tokio::time::{Instant, timeout_at};

use super::{
    OnboardingAudioLane, OnboardingDiscoverySeeds, OnboardingLaneTarget, WebResult,
    lane_sources::{MAX_LANE_QUERIES, balanced_web_results, explicit_feed_url},
};
use crate::{
    FeedValidationError, FeedValidator, ValidatedFeed,
    feed_validation::{parse_validated_feed_document, readable_title},
    public_http::PublicDocument,
    public_web::alternate_feed_urls,
};

const MAX_PAGES: usize = 18;
const MAX_ALTERNATES: usize = 18;
const MAX_PER_HOST: usize = 4;
const PARALLELISM: usize = 6;
const BUDGET: Duration = Duration::from_secs(6);

fn mentions(query: &str, topic: &str) -> bool {
    let lower = query.to_lowercase();
    let needle = topic.to_lowercase();
    !needle.is_empty()
        && lower.match_indices(&needle).any(|(start, text)| {
            !lower[..start].ends_with(char::is_alphanumeric)
                && !lower[start + text.len()..].starts_with(char::is_alphanumeric)
        })
}

pub(super) fn cover_topics(
    lanes: &mut Vec<OnboardingAudioLane>,
    inferred: &[String],
    eligible: Option<&[String]>,
) {
    use OnboardingLaneTarget::Feeds;
    if eligible == Some(&[]) {
        tracing::info!("onboarding plan explicitly excluded publication searches");
        lanes.retain(|lane| lane.target != Feeds);
        return;
    }
    let (mut topics, excluded): (Vec<_>, Vec<_>) = inferred.iter().cloned().partition(|topic| {
        eligible.is_none_or(|allowed| {
            allowed
                .iter()
                .any(|item| item.trim().eq_ignore_ascii_case(topic))
        })
    });
    if topics.is_empty() {
        tracing::warn!(
            "onboarding feed topics did not match inferred topics, keeping planned searches"
        );
        return;
    }
    if !excluded.is_empty() {
        for lane in lanes.iter_mut().filter(|lane| lane.target == Feeds) {
            lane.queries
                .retain(|query| !excluded.iter().any(|topic| mentions(query, topic)));
        }
        lanes.retain(|lane| lane.target != Feeds || !lane.queries.is_empty());
    }
    topics.sort_by_key(|topic| std::cmp::Reverse(topic.len()));
    ensure_feed_capacity(lanes, topics.len());
    let mut feeds = lanes
        .iter_mut()
        .filter(|lane| lane.target == Feeds)
        .collect::<Vec<_>>();
    let mut reserved = HashSet::new();
    let mut missing = Vec::new();
    for topic in &topics {
        let found = feeds.iter().enumerate().find_map(|(i, lane)| {
            lane.queries.iter().enumerate().find_map(|(j, query)| {
                (!reserved.contains(&(i, j)) && mentions(query, topic)).then_some((i, j))
            })
        });
        if let Some(slot) = found {
            reserved.insert(slot);
        } else {
            missing.push(topic);
        }
    }
    // Prefer unused slots, then replace the lowest ranked redundant queries.
    let mut slots = Vec::new();
    for (i, lane) in feeds.iter().enumerate() {
        slots.extend((lane.queries.len()..MAX_LANE_QUERIES).map(|j| (i, j)));
    }
    for (i, lane) in feeds.iter().enumerate() {
        slots.extend(
            (0..lane.queries.len())
                .rev()
                .map(|j| (i, j))
                .filter(|slot| !reserved.contains(slot)),
        );
    }
    for (topic, (i, j)) in missing.into_iter().zip(slots) {
        let query = feeds
            .iter()
            .flat_map(|lane| &lane.queries)
            .find_map(|query| {
                topics
                    .iter()
                    .find(|source| mentions(query, source) && query.contains(source.as_str()))
                    .map(|source| query.replacen(source, topic, 1))
            })
            .unwrap_or_else(|| format!("{topic} RSS"));
        let queries = &mut feeds[i].queries;
        if j == queries.len() {
            queries.push(query);
        } else {
            queries[j] = query;
        }
    }
    for lane in feeds.into_iter().filter(|lane| lane.queries.len() < 2) {
        lane.queries = super::refine_queries(
            Feeds,
            std::mem::take(&mut lane.queries),
            &lane.goal,
            &topics,
            &lane.goal,
        );
    }
}

fn ensure_feed_capacity(lanes: &mut Vec<OnboardingAudioLane>, topic_count: usize) {
    use OnboardingLaneTarget::Feeds;
    let required = topic_count.div_ceil(MAX_LANE_QUERIES);
    for index in lanes.iter().filter(|lane| lane.target == Feeds).count()..required {
        if lanes.len() == 5 {
            // Keep each other requested format represented.
            let Some(duplicate) = lanes.iter().rposition(|lane| {
                lane.target != Feeds
                    && lanes
                        .iter()
                        .filter(|other| other.target == lane.target)
                        .count()
                        > 1
            }) else {
                break;
            };
            lanes.remove(duplicate);
        }
        lanes.push(OnboardingAudioLane {
            name: format!("Publication search {}", index + 1),
            goal: "Find publisher feeds for the stated interests".to_owned(),
            target: Feeds,
            queries: Vec::new(),
        });
    }
}

struct Publication {
    result: WebResult,
    feed: ValidatedFeed,
}

#[derive(Default)]
pub(super) struct Pool(Vec<Publication>);

impl Pool {
    pub(super) fn results(&self) -> Vec<WebResult> {
        self.0
            .iter()
            .map(|entry| {
                let mut result = entry.result.clone();
                result.query = format!("Validated publication | {}", result.query);
                result
            })
            .collect()
    }

    pub(super) fn apply(
        self,
        seeds: &mut OnboardingDiscoverySeeds,
        validated: &mut HashMap<String, ValidatedFeed>,
        topics: &[String],
    ) {
        let mut available = self
            .0
            .into_iter()
            .map(|item| (item.feed.effective_url.clone(), item))
            .collect::<HashMap<_, _>>();
        let proposed = seeds.substacks.len();
        let mut covered = HashSet::new();
        let mut repeats = Vec::new();
        let mut selected = Vec::new();
        for mut seed in seeds.substacks.drain(..) {
            let Some(item) = seed.feed_url.as_ref().and_then(|url| available.remove(url)) else {
                continue;
            };
            seed.title = Some(item.result.title);
            seed.site_url = Some(item.result.url);
            validated.insert(item.feed.effective_url.clone(), item.feed);
            let query = item.result.query;
            let topic = topics
                .iter()
                .enumerate()
                .filter(|(_, topic)| mentions(&query, topic))
                .max_by_key(|(_, topic)| topic.len())
                .map(|(index, _)| index);
            if topic.is_some_and(|index| covered.insert(index)) {
                selected.push(seed);
            } else {
                repeats.push(seed);
            }
        }
        // The worker caps each kind before persistence. Rank across the entire shortlist first.
        selected.extend(repeats);
        seeds.substacks = selected;
        tracing::info!(
            proposed,
            selected = seeds.substacks.len(),
            supported_queries = covered.len(),
            "onboarding publication selection"
        );
    }
}

#[derive(Default)]
struct Requests {
    seen: HashSet<String>,
    per_host: HashMap<String, usize>,
}

impl Requests {
    fn claim(&mut self, raw: &str) -> Option<String> {
        let url = PublicUrl::parse(raw).ok()?;
        let mut url = url.as_url().clone();
        url.set_fragment(None);
        let count = self.per_host.entry(url.host_str()?.to_owned()).or_default();
        if *count >= MAX_PER_HOST || !self.seen.insert(url.to_string()) {
            return None;
        }
        *count += 1;
        Some(url.to_string())
    }
}

pub(super) async fn discover(results: Vec<WebResult>) -> Pool {
    discover_with(results, |url| async move {
        FeedValidator::new().fetch(&url).await
    })
    .await
}

enum Candidate {
    Feed(Box<Publication>),
    Alternates(Box<WebResult>, Vec<String>),
}

fn classify(mut item: WebResult, document: &PublicDocument, allow_html: bool) -> Option<Candidate> {
    let Some((feed, parsed)) = parse_validated_feed_document(document) else {
        if !allow_html {
            return None;
        }
        let mut links = alternate_feed_urls(&document.effective_url, &document.body);
        links.push(item.url.clone());
        return Some(Candidate::Alternates(Box::new(item), links));
    };
    // The worker accepts at most 2,048 URL characters. A truncated URL would miss
    // the exact validation and trigger a second request to a different address.
    if feed.effective_url.chars().count() > 2_048 {
        return None;
    }
    item.feed_url = Some(feed.effective_url.clone());
    item.url = parsed
        .links
        .iter()
        .filter(|link| matches!(link.rel.as_deref(), None | Some("alternate")))
        .find_map(|link| PublicUrl::parse(&link.href).ok())
        .map_or_else(|| feed.effective_url.clone(), |link| link.to_string());
    item.title = parsed
        .title
        .as_ref()
        .and_then(readable_title)
        .map_or(item.title, |title| title.chars().take(200).collect());
    if let Some(description) = parsed.description.as_ref().and_then(readable_title) {
        item.snippet = Some(
            description
                .chars()
                .take(super::DISCOVERY_SNIPPET_CHARS)
                .collect(),
        );
    }
    Some(Candidate::Feed(Box::new(Publication {
        result: item,
        feed,
    })))
}

fn ranked_candidates(results: Vec<WebResult>, requests: &mut Requests) -> Vec<(String, WebResult)> {
    let mut groups: Vec<Vec<WebResult>> = Vec::new();
    for item in results {
        if let Some(group) = groups.iter_mut().find(|group| group[0].query == item.query) {
            group.push(item);
        } else {
            groups.push(vec![item]);
        }
    }
    for group in &mut groups {
        group.sort_by_key(|item| explicit_feed_url(item).is_none());
    }
    balanced_web_results(groups, usize::MAX)
        .into_iter()
        .filter_map(|item| {
            let url = explicit_feed_url(&item)
                .and_then(|url| requests.claim(&url))
                .or_else(|| requests.claim(&item.url))?;
            Some((url, item))
        })
        .take(MAX_PAGES)
        .collect()
}

async fn discover_with<F, Fut>(results: Vec<WebResult>, fetch: F) -> Pool
where
    F: Fn(String) -> Fut + Sync,
    Fut: Future<Output = Result<Option<PublicDocument>, FeedValidationError>> + Send,
{
    let deadline = Instant::now() + BUDGET;
    let mut requests = Requests::default();
    let mut batch = ranked_candidates(results, &mut requests);
    let mut pool = Pool::default();
    let mut final_urls = HashSet::new();
    let mut validated = 0;
    let mut errors = 0;
    let mut timed_out = 0;
    let mut invalid = 0;
    for until in [deadline - BUDGET / 2, deadline] {
        let mut outstanding = batch.len();
        let mut pending = stream::iter(batch.into_iter().enumerate())
            .map(|(index, (url, item))| {
                let response = fetch(url);
                async move { (index, item, response.await) }
            })
            .buffer_unordered(PARALLELISM);
        let mut completed = Vec::new();
        while Instant::now() < until {
            let Ok(Some((index, item, outcome))) = timeout_at(until, pending.next()).await else {
                break;
            };
            outstanding -= 1;
            match outcome {
                Ok(Some(document)) => {
                    if let Some(candidate) = classify(item, &document, until < deadline) {
                        completed.push((index, candidate));
                    } else {
                        invalid += 1;
                    }
                }
                Ok(None) => invalid += 1,
                Err(_) => errors += 1,
            }
        }
        timed_out += outstanding;
        completed.sort_by_key(|(index, _)| *index);
        batch = Vec::new();
        for (_, candidate) in completed {
            match candidate {
                Candidate::Feed(item) => {
                    validated += 1;
                    let url = &item.feed.effective_url;
                    let (path, query) = url
                        .split_once('?')
                        .map_or((url.as_str(), None), |(path, query)| {
                            (path, Some(query.to_owned()))
                        });
                    if final_urls.insert((path.trim_end_matches('/').to_owned(), query)) {
                        pool.0.push(*item);
                    }
                }
                Candidate::Alternates(item, links) => {
                    let remaining = MAX_ALTERNATES - batch.len();
                    for url in links
                        .into_iter()
                        .filter_map(|url| requests.claim(&url))
                        .take(remaining.min(2))
                    {
                        batch.push((url, (*item).clone()));
                    }
                }
            }
        }
    }
    tracing::info!(
        candidates = requests.seen.len(),
        errors,
        timed_out,
        invalid,
        validated,
        unique_feeds = pool.0.len(),
        "onboarding feed pool"
    );
    pool
}

#[cfg(test)]
#[path = "onboarding_publications_tests.rs"]
mod tests;
