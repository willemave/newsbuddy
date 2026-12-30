use super::*;
use crate::onboarding_flow::{OnboardingAudioPlan, OnboardingSuggestionSeed, normalize_audio_plan};

fn search(query: &str, url: &str) -> WebResult {
    WebResult {
        title: "Directory listing".to_owned(),
        url: url.to_owned(),
        query: query.to_owned(),
        snippet: None,
        published_date: None,
        feed_url: None,
        feed_evidence: None,
    }
}

fn plan() -> OnboardingAudioPlan {
    let lane = |topic: &str| OnboardingAudioLane {
        name: topic.to_owned(),
        goal: topic.to_owned(),
        target: OnboardingLaneTarget::Feeds,
        queries: [
            "independent newsletters",
            "publications RSS",
            "weekly newsletters",
            "research RSS",
        ]
        .map(|format| format!("{topic} {format}"))
        .to_vec(),
    };
    OnboardingAudioPlan {
        excluded_formats: Vec::new(),
        feed_topics: None,
        inferred_topics: ["Technology", "Piano", "Art"].map(str::to_owned).to_vec(),
        topic_summary: "Technology, piano and art".to_owned(),
        lanes: vec![lane("Technology"), lane("Art")],
    }
}

#[test]
fn mixed_interests_reserve_piano_before_persisting_executable_queries() {
    let plan = normalize_audio_plan(plan(), "tech piano art");
    let feeds = plan
        .lanes
        .iter()
        .filter(|lane| lane.target == OnboardingLaneTarget::Feeds)
        .collect::<Vec<_>>();
    assert_eq!(feeds.len(), 2);
    for lane in &feeds {
        assert_eq!(lane.queries.len(), MAX_LANE_QUERIES);
        assert_eq!(lane.queries, super::super::lane_sources::lane_queries(lane));
    }
    for topic in &plan.inferred_topics {
        assert!(
            feeds
                .iter()
                .flat_map(|lane| &lane.queries)
                .any(|query| mentions(query, topic))
        );
    }
    assert!(!mentions("Startup newsletters", "Art"));
}

#[test]
fn planner_can_exclude_feeds_or_limit_them_to_specific_topics() {
    let mut podcast_only = plan();
    podcast_only.feed_topics = Some(Vec::new());
    podcast_only.excluded_formats = vec![OnboardingLaneTarget::Feeds, OnboardingLaneTarget::Reddit];
    podcast_only.lanes.clear();
    let mut restricted = plan();
    restricted.feed_topics = Some(vec!["Art".to_owned()]);
    let matched = normalize_audio_plan(restricted, "tech and piano podcasts, art newsletters");
    let queries = matched
        .lanes
        .iter()
        .filter(|lane| lane.target == OnboardingLaneTarget::Feeds)
        .flat_map(|lane| &lane.queries)
        .collect::<Vec<_>>();
    assert!(!queries.is_empty());
    assert!(queries.iter().all(|query| mentions(query, "Art")));
    let plan = normalize_audio_plan(podcast_only, "only podcasts");
    assert_eq!(plan.lanes.len(), 1);
    assert_eq!(plan.lanes[0].target, OnboardingLaneTarget::Podcasts);
}

fn seed(url: &str) -> OnboardingSuggestionSeed {
    serde_json::from_value(serde_json::json!({"feed_url":url})).unwrap()
}

#[tokio::test]
async fn recorded_search_resolves_alternates_and_redirects_then_prefers_unique_publishers() {
    let mut directory = search("Art RSS", "https://directory.example.org/art/");
    directory.snippet = Some("Feed: https://art.example.org/rss".to_owned());
    let results = vec![
        search("Piano RSS", "https://piano.example.org/"),
        search("Art RSS", "https://duplicate.example.org/feed"),
        search("Art RSS", "https://other.example.org/feed"),
        search("Technology RSS", "https://invalid.example.org/feed"),
        directory,
    ];
    let pool = discover_with(results,|url|async move {
        let art = r#"<rss version="2.0"><channel><title>Art journal</title><link>https://art.example.org/</link><description>Reviews</description></channel></rss>"#;
        let (effective,body) = match url.as_str() {
            "https://piano.example.org/" => ("https://piano.example.org/journal/",r#"<html><head>
              <link rel="alternate" type="application/rss+xml" href="http://127.0.0.1/rss"/>
              <link rel="alternate" type="application/atom+xml" href="updates.atom"/>
              </head></html>"#),
            "https://piano.example.org/journal/updates.atom" => (url.as_str(), r#"<feed xmlns="http://www.w3.org/2005/Atom"><id>urn:piano</id><title>Piano lesson</title><updated>2026-01-01T00:00:00Z</updated></feed>"#),
            "https://duplicate.example.org/feed" | "https://art.example.org/rss" => ("https://art.example.org/rss",art),
            "https://other.example.org/feed" => (url.as_str(),r#"<rss version="2.0"><channel><title>Other journal</title><link>https://other.example.org/</link><description>Arts</description></channel></rss>"#),
            "https://invalid.example.org/feed" => (url.as_str(),"<html>no feed</html>"),
            other => panic!("unexpected request {other}"),
        };
        Ok(Some(PublicDocument { effective_url:PublicUrl::parse(effective).unwrap(),body:body.as_bytes().to_vec() }))
    }).await;
    assert_eq!(pool.results().len(), 3);
    let mut seeds = OnboardingDiscoverySeeds {
        substacks: [
            "https://art.example.org/rss",
            "https://other.example.org/feed",
            "https://invalid.example.org/feed",
            "https://piano.example.org/journal/updates.atom",
            "https://art.example.org/rss",
        ]
        .map(seed)
        .to_vec(),
        ..Default::default()
    };
    let mut validated = HashMap::new();
    pool.apply(&mut seeds, &mut validated, &plan().inferred_topics);
    assert_eq!(validated.len(), 3);
    assert_eq!(seeds.substacks.len(), 3);
    assert_eq!(
        seeds.substacks[0].site_url.as_deref(),
        Some("https://art.example.org/")
    );
    assert_eq!(seeds.substacks[0].title.as_deref(), Some("Art journal"));
    assert_eq!(seeds.substacks[1].title.as_deref(), Some("Piano lesson"));
    assert_eq!(seeds.substacks[2].title.as_deref(), Some("Other journal"));
}

#[test]
fn search_budget_reserves_other_hosts_and_topics() {
    let mut results = (0..40)
        .map(|i| search("A", &format!("https://one.example.org/{i}")))
        .collect::<Vec<_>>();
    results.extend((0..40).map(|i| search("B", &format!("https://b{i}.example.org/"))));
    let ranked = ranked_candidates(results, &mut Requests::default());
    assert_eq!(ranked.len(), MAX_PAGES);
    assert_eq!(
        ranked.iter().filter(|(_, item)| item.query == "A").count(),
        MAX_PER_HOST
    );
    assert_eq!(ranked[1].1.query, "B");
}

#[tokio::test]
async fn distinct_sixth_publication_precedes_repeats_at_worker_cutoff() {
    let mut results = (0..5)
        .map(|index| search("Art RSS", &format!("https://art{index}.example.org/rss")))
        .collect::<Vec<_>>();
    results.push(search("Piano RSS", "https://piano.example.org/feed"));
    let mut seeds = OnboardingDiscoverySeeds {
        substacks: results.iter().map(|result| seed(&result.url)).collect(),
        ..Default::default()
    };
    let pool = discover_with(results, |url| async move {
        Ok(Some(PublicDocument { effective_url:PublicUrl::parse(&url).unwrap(),body:br#"<rss version="2.0"><channel><title>Journal</title><description>Issue</description></channel></rss>"#.to_vec() }))
    }).await;
    pool.apply(&mut seeds, &mut HashMap::new(), &plan().inferred_topics);
    let persisted = seeds
        .substacks
        .iter()
        .take(5)
        .map(|seed| seed.feed_url.as_deref().unwrap())
        .collect::<Vec<_>>();
    assert_eq!(persisted.len(), 5);
    assert!(persisted.contains(&"https://piano.example.org/feed"));
    assert!(!persisted.contains(&"https://art4.example.org/rss"));
}

#[tokio::test]
async fn hyperallergic_uses_the_advertised_feed_instead_of_guessing_a_path() {
    // Reduced to discovery metadata from the publisher on 2026-12-30 UTC. /feed/ returned 404.
    const HOME: &str = "https://hyperallergic.com/";
    const RSS: &str = "https://hyperallergic.com/latest/rss/";
    let pool = discover_with(vec![search("Art", HOME)], |url| async move {
        let body = match url.as_str() {
            HOME => r#"<link rel="alternate" type="application/rss+xml" title="Hyperallergic" href="https://hyperallergic.com/latest/rss/">"#,
            RSS => r#"<rss version="2.0"><channel><title><![CDATA[Hyperallergic]]></title><link>https://hyperallergic.com/</link></channel></rss>"#,
            other => panic!("unexpected request {other}"),
        };
        Ok(Some(PublicDocument {
            effective_url: PublicUrl::parse(&url).unwrap(),
            body: body.as_bytes().to_vec(),
        }))
    })
    .await;
    let results = pool.results();
    assert_eq!(results.len(), 1);
    assert_eq!(results[0].feed_url.as_deref(), Some(RSS));
    assert_eq!(results[0].title, "Hyperallergic");
}
