use super::{
    AggregatorKey, FeedScrapeTarget, ScrapeGatewayError, ScrapedItem, exceeds_response_limit,
    is_external_reddit_url, normalize_feed_head, normalize_http_url,
};
use std::collections::BTreeSet;

#[test]
fn aggregator_names_accept_legacy_display_aliases() {
    assert_eq!(
        AggregatorKey::parse("Hacker News"),
        Some(AggregatorKey::HackerNews)
    );
    assert_eq!(
        AggregatorKey::parse("BrutalistReport"),
        Some(AggregatorKey::Brutalist)
    );
    assert_eq!(AggregatorKey::parse("missing"), None);
}

#[test]
fn result_urls_are_normalized_and_fragments_removed() {
    assert_eq!(
        normalize_http_url("http://example.com/post#section").as_deref(),
        Some("https://example.com/post")
    );
    assert_eq!(
        normalize_http_url("https://example.com/post/?page=1#section").as_deref(),
        Some("https://example.com/post?page=1")
    );
    assert_eq!(
        normalize_http_url("https://example.com/").as_deref(),
        Some("https://example.com/")
    );
}

#[test]
fn reddit_internal_links_do_not_enter_news_ingestion() {
    assert!(!is_external_reddit_url(
        "https://www.reddit.com/r/rust/comments/1"
    ));
    assert!(is_external_reddit_url("https://blog.rust-lang.org/post"));
}

#[test]
fn configured_feed_fetch_can_disable_only_the_response_size_limit() {
    assert!(!exceeds_response_limit(u64::MAX, None));
    assert!(exceeds_response_limit(21, Some(20)));
}

fn normalize_feed_document(
    target: &FeedScrapeTarget,
    bytes: &[u8],
) -> Result<super::ScrapeProviderOutcome, ScrapeGatewayError> {
    Ok(normalize_feed_head(target, bytes)?.before_first_known(&BTreeSet::new()))
}

fn podcast_target() -> FeedScrapeTarget {
    FeedScrapeTarget {
        config_id: 42,
        user_id: 7,
        scraper_type: "podcast_rss".to_owned(),
        display_name: Some("Test show".to_owned()),
        feed_url: "https://feeds.example.test/show.xml".to_owned(),
        limit: 10,
        fingerprint: "fixture".to_owned(),
    }
}

#[test]
fn podcast_feed_normalization_keeps_audio_and_episode_identity() {
    let document = br#"<?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0">
          <channel>
            <title>Raw feed title</title>
            <description>A fixture podcast</description>
            <itunes:author xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">Feed author</itunes:author>
            <item>
              <guid>episode-1</guid>
              <title>Episode one</title>
              <link>https://example.test/episodes/1</link>
              <enclosure url="https://cdn.example.test/episodes/1.mp3" type="audio/mpeg" />
              <itunes:episode xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">7</itunes:episode>
              <itunes:duration xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">20:34</itunes:duration>
              <description>Episode notes</description>
            </item>
          </channel>
        </rss>"#;

    let outcome =
        normalize_feed_document(&podcast_target(), document).expect("feed should normalize");

    assert!(outcome.item_errors.is_empty());
    let [ScrapedItem::Content(item)] = outcome.items.as_slice() else {
        panic!("expected one podcast item: {outcome:#?}");
    };
    assert_eq!(item.url, "https://example.test/episodes/1");
    assert_eq!(item.content_type, "podcast");
    assert_eq!(item.platform, "podcast");
    assert_eq!(item.config_id, 42);
    assert_eq!(item.source.as_deref(), Some("Test show"));
    assert_eq!(item.metadata["feed_name"], "Test show");
    assert_eq!(item.metadata["feed_title"], "Raw feed title");
    assert_eq!(item.metadata["author"], "Feed author");
    assert_eq!(
        item.metadata
            .get("audio_url")
            .and_then(|value| value.as_str()),
        Some("https://cdn.example.test/episodes/1.mp3")
    );
    assert_eq!(item.metadata["description"], "Episode notes");
    assert_eq!(item.metadata["word_count"], 2);
    assert_eq!(item.metadata["episode_number"], 7);
    assert_eq!(item.metadata["duration"], 1_234);
    assert_eq!(item.metadata["duration_seconds"], 1_234);
}

#[test]
fn podcast_feed_uses_audio_enclosure_instead_of_nested_html_player() {
    let document = br#"<rss version="2.0" xmlns:media="http://search.yahoo.com/mrss/">
      <channel><title>Planetary Radio</title><item>
        <guid isPermaLink="false">episode</guid><title>NIAC symposium</title>
        <link>https://omny.fm/shows/planetary-radio/episode</link>
        <media:content url="https://traffic.omny.fm/episode/audio.mp3" type="audio/mpeg">
          <media:player url="https://omny.fm/shows/planetary-radio/episode/embed?media=Audio"/>
        </media:content>
        <enclosure url="https://traffic.omny.fm/episode/audio.mp3" type="audio/mpeg"/>
      </item></channel></rss>"#;
    let outcome = normalize_feed_document(&podcast_target(), document).unwrap();
    let [ScrapedItem::Content(item)] = outcome.items.as_slice() else {
        panic!("expected one episode: {outcome:#?}");
    };
    assert_eq!(
        item.metadata["audio_url"],
        "https://traffic.omny.fm/episode/audio.mp3"
    );
    assert_eq!(item.url, "https://omny.fm/shows/planetary-radio/episode");
}

#[test]
fn podcast_feed_uses_media_content_without_enclosure_instead_of_player() {
    let document = br#"<rss version="2.0" xmlns:media="http://search.yahoo.com/mrss/">
      <channel><title>Planetary Radio</title><item>
        <guid isPermaLink="false">episode</guid><title>NIAC symposium</title>
        <link>https://omny.fm/shows/planetary-radio/episode</link>
        <media:content url="https://traffic.omny.fm/episode/audio.mp3" type="audio/mpeg">
          <media:player url="https://omny.fm/shows/planetary-radio/episode/embed?media=Audio"/>
        </media:content>
      </item></channel></rss>"#;
    let outcome = normalize_feed_document(&podcast_target(), document).unwrap();
    let [ScrapedItem::Content(item)] = outcome.items.as_slice() else {
        panic!("expected one episode: {outcome:#?}");
    };
    assert_eq!(
        item.metadata["audio_url"],
        "https://traffic.omny.fm/episode/audio.mp3"
    );
}

#[test]
fn podcast_feed_uses_unique_enclosures_when_entries_share_a_homepage() {
    let document = br#"<rss version="2.0">
        <channel>
          <title>Test show</title>
          <item>
            <guid>episode-2</guid>
            <title>Episode two</title>
            <link>https://example.test/shows/test-show</link>
            <enclosure url="https://cdn.example.test/episodes/2.mp3" type="audio/mpeg" />
          </item>
          <item>
            <guid>episode-1</guid>
            <title>Episode one</title>
            <link>https://example.test/shows/test-show</link>
            <enclosure url="https://cdn.example.test/episodes/1.mp3" type="audio/mpeg" />
          </item>
        </channel>
      </rss>"#;

    let outcome =
        normalize_feed_document(&podcast_target(), document).expect("feed should normalize");

    assert!(outcome.item_errors.is_empty());
    let urls = outcome
        .items
        .iter()
        .map(|item| match item {
            ScrapedItem::Content(item) => item.url.as_str(),
            ScrapedItem::News(_) => panic!("expected podcast content"),
        })
        .collect::<Vec<_>>();
    assert_eq!(
        urls,
        [
            "https://cdn.example.test/episodes/2.mp3",
            "https://cdn.example.test/episodes/1.mp3"
        ]
    );
}

#[test]
fn podcast_feed_uses_enclosure_when_entry_has_no_page_link() {
    let document = br#"<rss version="2.0">
        <channel>
          <title>Test show</title>
          <item>
            <guid>episode-1</guid>
            <title>Episode one</title>
            <enclosure url="https://cdn.example.test/episodes/1.mp3" type="audio/mpeg" />
          </item>
        </channel>
      </rss>"#;

    let outcome =
        normalize_feed_document(&podcast_target(), document).expect("feed should normalize");

    let [ScrapedItem::Content(item)] = outcome.items.as_slice() else {
        panic!("expected one podcast item: {outcome:#?}");
    };
    assert_eq!(item.url, "https://cdn.example.test/episodes/1.mp3");
    assert_eq!(item.metadata["audio_url"], item.url);
}

#[test]
fn substack_feed_filters_audio_posts_by_title() {
    let target = FeedScrapeTarget {
        config_id: 42,
        user_id: 7,
        scraper_type: "substack".to_owned(),
        display_name: Some("Test publication".to_owned()),
        feed_url: "https://example.substack.com/feed".to_owned(),
        limit: 10,
        fingerprint: "fixture".to_owned(),
    };
    let document = br#"<rss version="2.0"><channel><title>Test publication</title>
        <item><guid>article</guid><title>An article</title><link>https://example.substack.com/p/article</link></item>
        <item><guid>audio</guid><title>Podcast: an interview</title><link>https://example.substack.com/p/audio</link></item>
      </channel></rss>"#;

    let outcome = normalize_feed_document(&target, document).expect("feed should normalize");

    assert_eq!(outcome.items.len(), 1);
    let ScrapedItem::Content(item) = &outcome.items[0] else {
        panic!("expected article content");
    };
    assert_eq!(item.url, "https://example.substack.com/p/article");
}

#[test]
fn feed_body_preserves_internal_whitespace() {
    let target = FeedScrapeTarget {
        config_id: 42,
        user_id: 7,
        scraper_type: "atom".to_owned(),
        display_name: Some("Test publication".to_owned()),
        feed_url: "https://example.test/feed.xml".to_owned(),
        limit: 10,
        fingerprint: "fixture".to_owned(),
    };
    let document = br#"<feed xmlns="http://www.w3.org/2005/Atom">
        <title>Test publication</title>
        <entry>
          <id>article</id><title>An article</title>
          <link href="https://example.test/article" />
          <content type="html">  &lt;pre&gt;first
    second&lt;/pre&gt;  </content>
        </entry>
      </feed>"#;

    let outcome = normalize_feed_document(&target, document).expect("feed should normalize");
    let [ScrapedItem::Content(item)] = outcome.items.as_slice() else {
        panic!("expected one article: {outcome:#?}");
    };
    assert_eq!(item.metadata["rss_content"], "<pre>first\n    second</pre>");
}

#[test]
fn feed_source_falls_back_to_feed_domain() {
    let target = FeedScrapeTarget {
        config_id: 42,
        user_id: 7,
        scraper_type: "atom".to_owned(),
        display_name: None,
        feed_url: "https://www.example.test/feeds/main.xml".to_owned(),
        limit: 10,
        fingerprint: "fixture".to_owned(),
    };
    let document = br#"<feed xmlns="http://www.w3.org/2005/Atom">
        <entry>
          <id>article</id><title>An article</title>
          <link href="https://example.test/article" />
        </entry>
      </feed>"#;

    let outcome = normalize_feed_document(&target, document).expect("feed should normalize");
    let [ScrapedItem::Content(item)] = outcome.items.as_slice() else {
        panic!("expected one article: {outcome:#?}");
    };
    assert_eq!(item.source.as_deref(), Some("example.test"));
    assert_eq!(item.metadata["source"], "example.test");
}

#[test]
fn podcast_feed_reports_entries_without_audio() {
    let document = br#"<?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0">
          <channel>
            <title>Test show</title>
            <item>
              <guid>episode-without-audio</guid>
              <title>Episode without audio</title>
              <link>https://example.test/episodes/missing</link>
            </item>
          </channel>
        </rss>"#;

    let outcome =
        normalize_feed_document(&podcast_target(), document).expect("feed should normalize");

    assert!(outcome.items.is_empty());
    assert_eq!(outcome.item_errors.len(), 1);
    assert!(outcome.item_errors[0].contains("no usable audio enclosure"));
}

#[test]
fn invalid_feed_has_a_stable_diagnostic_code() {
    let error = normalize_feed_document(&podcast_target(), b"not a feed")
        .expect_err("invalid bytes should fail parsing");

    assert_eq!(error.diagnostic_code(), "invalid_feed");
    assert_eq!(error.http_status(), None);
    assert!(error.retryable());
    assert!(matches!(error, ScrapeGatewayError::Feed(_)));
}

#[test]
fn retained_feed_catchup_skips_known_and_malformed_entries_before_limiting() {
    let mut target = podcast_target();
    target.limit = 2;
    let known = BTreeSet::from(["https://example.com/one.mp3".to_owned()]);
    let document = br#"<rss version="2.0"><channel><title>Show</title><link>https://example.com</link><description>Show</description>
    <item><guid>broken</guid><title>Missing enclosure</title></item>
    <item><guid>one</guid><enclosure url="https://example.com/one.mp3" type="audio/mpeg" length="10"/></item>
    <item><guid>two</guid><enclosure url="https://example.com/two.mp3" type="audio/mpeg" length="10"/></item>
    <item><guid>three</guid><enclosure url="https://example.com/three.mp3" type="audio/mpeg" length="10"/></item>
    </channel></rss>"#;
    let result =
        super::feed::normalize_feed_backfill(&target, document, &target.feed_url, &known).unwrap();
    let urls = result
        .items
        .iter()
        .filter_map(|item| match item {
            ScrapedItem::Content(item) => Some(item.url.as_str()),
            ScrapedItem::News(_) => None,
        })
        .collect::<Vec<_>>();
    assert_eq!(
        urls,
        vec![
            "https://example.com/two.mp3",
            "https://example.com/three.mp3"
        ]
    );
    assert_eq!(result.item_errors.len(), 1);
}

#[test]
fn scheduled_feed_stops_at_known_frontier_without_hiding_newer_usable_entries() {
    let mut target = podcast_target();
    target.limit = 10;
    let known = BTreeSet::from(["https://example.com/known.mp3".to_owned()]);
    let document = br#"<rss version="2.0"><channel><title>Show</title>
    <item><guid>broken</guid><title>Missing enclosure</title></item>
    <item><guid>new</guid><enclosure url="https://example.com/new.mp3" type="audio/mpeg" length="10"/></item>
    <item><guid>duplicate</guid><enclosure url="https://example.com/new.mp3" type="audio/mpeg" length="10"/></item>
    <item><guid>also-broken</guid><title>Missing audio</title></item>
    <item><guid>known</guid><enclosure url="https://example.com/known.mp3" type="audio/mpeg" length="10"/></item>
    <item><guid>late-error</guid><title>Missing enclosure</title></item>
    <item><guid>archive</guid><enclosure url="https://example.com/archive.mp3" type="audio/mpeg" length="10"/></item>
    </channel></rss>"#;

    let result = normalize_feed_head(&target, document)
        .unwrap()
        .before_first_known(&known);
    let urls = result
        .items
        .iter()
        .filter_map(|item| match item {
            ScrapedItem::Content(item) => Some(item.url.as_str()),
            ScrapedItem::News(_) => None,
        })
        .collect::<Vec<_>>();

    assert_eq!(urls, vec!["https://example.com/new.mp3"]);
    assert_eq!(result.item_errors.len(), 2);
    assert!(result.item_errors[0].starts_with("broken:"));
    assert!(result.item_errors[1].starts_with("also-broken:"));
}

#[test]
fn scheduled_missing_frontier_and_oversized_head_stay_bounded() {
    let mut target = podcast_target();
    target.limit = 2;
    let mut known = BTreeSet::from(["https://example.com/removed.mp3".to_owned()]);
    let document = br#"<rss version="2.0"><channel><title>Undated reordered feed</title>
    <item><guid>stable-id</guid><enclosure url="https://example.com/changed.mp3" type="audio/mpeg"/></item>
    <item><guid>b</guid><enclosure url="https://example.com/b.mp3" type="audio/mpeg"/></item>
    <item><guid>c</guid><enclosure url="https://example.com/c.mp3" type="audio/mpeg"/></item>
    </channel></rss>"#;
    let first = normalize_feed_head(&target, document)
        .unwrap()
        .before_first_known(&known);
    assert_eq!(first.items.len(), 2);
    for item in first.items {
        if let ScrapedItem::Content(item) = item {
            known.insert(item.url);
        }
    }
    assert!(
        normalize_feed_head(&target, document)
            .unwrap()
            .before_first_known(&known)
            .items
            .is_empty()
    );
    let explicit =
        super::feed::normalize_feed_backfill(&target, document, &target.feed_url, &known).unwrap();
    assert_eq!(
        explicit.items.len(),
        1,
        "remaining history requires explicit catch-up"
    );
}

#[test]
fn an_oversized_url_does_not_starve_the_usable_feed_tail() {
    let mut target = podcast_target();
    target.limit = 1;
    let document = format!(
        r#"<rss version="2.0"><channel><title>Show</title><item><title>Poison</title><enclosure url="https://cdn.example/{}.mp3" type="audio/mpeg"/></item><item><title>Good</title><enclosure url="https://cdn.example/good.mp3" type="audio/mpeg"/></item></channel></rss>"#,
        "x".repeat(2050)
    );
    let outcome = normalize_feed_document(&target, document.as_bytes()).unwrap();
    assert_eq!(outcome.items.len(), 1);
    assert_eq!(outcome.item_errors.len(), 1);
    let ScrapedItem::Content(item) = &outcome.items[0] else {
        panic!("content expected")
    };
    assert_eq!(item.title.as_deref(), Some("Good"));
}

#[test]
fn configured_atom_feed_resolves_relative_entry_and_audio_urls() {
    let document = br#"<feed xmlns="http://www.w3.org/2005/Atom">
      <title>Test show</title><entry><id>episode</id><title>Episode</title>
      <link href="../episodes/one"/>
      <link rel="enclosure" href="audio/one.mp3" type="audio/mpeg"/>
      </entry></feed>"#;
    let outcome = normalize_feed_document(&podcast_target(), document).unwrap();
    assert!(outcome.item_errors.is_empty(), "{outcome:#?}");
    let [ScrapedItem::Content(item)] = outcome.items.as_slice() else {
        panic!("expected one episode: {outcome:#?}");
    };
    assert_eq!(item.url, "https://feeds.example.test/episodes/one");
    assert_eq!(
        item.metadata["audio_url"],
        "https://feeds.example.test/audio/one.mp3"
    );
}

#[test]
fn configured_feed_respects_explicit_xml_base() {
    let mut target = podcast_target();
    target.scraper_type = "atom".to_owned();
    let document = br#"<feed xmlns="http://www.w3.org/2005/Atom" xml:base="https://publisher.example/articles/">
      <title>Publication</title><entry><id>article</id><title>Article</title>
      <link href="one"/></entry></feed>"#;
    let outcome = normalize_feed_document(&target, document).unwrap();
    let [ScrapedItem::Content(item)] = outcome.items.as_slice() else {
        panic!("expected one article: {outcome:#?}");
    };
    assert_eq!(item.url, "https://publisher.example/articles/one");
}

#[test]
fn large_article_feed_respects_the_selection_limit() {
    use std::fmt::Write as _;
    let mut target = podcast_target();
    target.scraper_type = "atom".to_owned();
    target.limit = 10;
    let mut document = String::from("<rss version=\"2.0\"><channel><title>Archive</title>");
    for index in 0..10_000 {
        write!(document, "<item><guid>article-{index}</guid><title>Article {index}</title><link>https://example.test/articles/{index}</link><description>A brief article description.</description></item>").unwrap();
    }
    document.push_str("</channel></rss>");
    let benchmark = std::env::var_os("NEWSLY_FEED_BENCHMARK").is_some();
    let mut samples = Vec::new();
    for _ in 0..if benchmark { 11 } else { 1 } {
        let start = std::time::Instant::now();
        let outcome = normalize_feed_document(
            std::hint::black_box(&target),
            std::hint::black_box(document.as_bytes()),
        )
        .unwrap();
        assert_eq!(outcome.items.len(), 10);
        assert!(
            matches!(&outcome.items[9], ScrapedItem::Content(item) if item.url == "https://example.test/articles/9")
        );
        samples.push(start.elapsed().as_secs_f64() * 1_000.0);
    }
    if !benchmark {
        return;
    }
    samples.remove(0);
    samples.sort_by(f64::total_cmp);
    eprintln!(
        "large_article_feed entries=10000 selected=10 bytes={} samples_ms={samples:?} median_ms={}",
        document.len(),
        samples[4].midpoint(samples[5])
    );
}

#[test]
fn configured_rss_feed_resolves_relative_entry_and_audio_urls() {
    let document = br#"<rss version="2.0"><channel><title>Test show</title>
      <item><guid>episode</guid><title>Episode</title><link>../episodes/one</link>
      <enclosure url="audio/one.mp3" type="audio/mpeg"/></item>
    </channel></rss>"#;
    let outcome = normalize_feed_document(&podcast_target(), document).unwrap();
    assert!(outcome.item_errors.is_empty(), "{outcome:#?}");
    let [ScrapedItem::Content(item)] = outcome.items.as_slice() else {
        panic!("expected one episode: {outcome:#?}");
    };
    assert_eq!(item.url, "https://feeds.example.test/episodes/one");
    assert_eq!(
        item.metadata["audio_url"],
        "https://feeds.example.test/audio/one.mp3"
    );
}

#[test]
fn redirected_feed_uses_effective_base_and_preserves_configured_provenance() {
    let target = podcast_target();
    let document = br#"<rss version="2.0"><channel><title>Show</title>
      <item><guid>episode</guid><title>Episode</title><link>episodes/one</link>
      <enclosure url="audio/one.mp3" type="audio/mpeg"/></item>
    </channel></rss>"#;
    let outcome = super::feed::normalize_feed_document_at(
        &target,
        document,
        "https://publisher.example/new/feed.xml",
        &BTreeSet::new(),
    )
    .unwrap()
    .before_first_known(&BTreeSet::new());
    assert!(outcome.item_errors.is_empty(), "{outcome:#?}");
    let [ScrapedItem::Content(item)] = outcome.items.as_slice() else {
        panic!("expected one episode: {outcome:#?}");
    };
    assert_eq!(item.url, "https://publisher.example/new/episodes/one");
    assert_eq!(
        item.metadata["audio_url"],
        "https://publisher.example/new/audio/one.mp3"
    );
    assert_eq!(item.metadata["feed_url"], target.feed_url);
    assert_eq!(item.config_id, target.config_id);
}

#[test]
fn relative_feed_self_links_do_not_hide_later_articles() {
    let mut target = podcast_target();
    target.scraper_type = "atom".to_owned();
    target.limit = 1;
    let known = BTreeSet::from([target.feed_url.clone()]);
    let document = br##"<feed xmlns="http://www.w3.org/2005/Atom"><title>Publication</title>
      <entry><id>empty</id><title>Empty link</title><link href=""/></entry>
      <entry><id>fragment</id><title>Fragment link</title><link href="#"/></entry>
      <entry><id>usable</id><title>Article</title><link href="../articles/one"/></entry>
    </feed>"##;
    let outcome = normalize_feed_head(&target, document)
        .unwrap()
        .before_first_known(&known);
    let [ScrapedItem::Content(item)] = outcome.items.as_slice() else {
        panic!("expected the usable tail article: {outcome:#?}");
    };
    assert_eq!(item.url, "https://feeds.example.test/articles/one");
    assert_eq!(outcome.item_errors.len(), 2);
}

#[test]
fn invalid_optional_feed_base_does_not_reject_absolute_item_urls() {
    let mut target = podcast_target();
    target.feed_url = "not-a-url".to_owned();
    let document = br#"<rss version="2.0"><channel><title>Show</title>
      <item><guid>episode</guid><title>Episode</title>
      <enclosure url="https://cdn.example/one.mp3" type="audio/mpeg"/></item>
    </channel></rss>"#;
    let outcome = normalize_feed_document(&target, document).unwrap();
    assert_eq!(outcome.items.len(), 1);
    assert!(outcome.item_errors.is_empty());
}

#[test]
fn podcast_feed_self_link_falls_back_to_audio_identity() {
    let document = br##"<feed xmlns="http://www.w3.org/2005/Atom"><title>Show</title>
      <entry><id>episode</id><title>Episode</title><link href="#"/>
      <link rel="enclosure" href="audio/one.mp3" type="audio/mpeg"/></entry>
    </feed>"##;
    let outcome = normalize_feed_document(&podcast_target(), document).unwrap();
    assert!(outcome.item_errors.is_empty());
    let [ScrapedItem::Content(item)] = outcome.items.as_slice() else {
        panic!("expected an episode: {outcome:#?}");
    };
    assert_eq!(item.url, "https://feeds.example.test/audio/one.mp3");
}

#[test]
fn redirected_feed_alias_self_link_does_not_hide_later_articles() {
    let mut target = podcast_target();
    target.scraper_type = "atom".to_owned();
    target.limit = 1;
    let known = BTreeSet::from([target.feed_url.clone()]);
    let document = br#"<rss version="2.0"><channel><title>Publication</title>
      <item><guid>self</guid><title>Feed alias</title><link>https://feeds.example.test/show.xml</link></item>
      <item><guid>usable</guid><title>Article</title><link>../articles/one</link></item>
    </channel></rss>"#;
    let outcome = super::feed::normalize_feed_document_at(
        &target,
        document,
        "https://publisher.example/new/feed.xml",
        &BTreeSet::new(),
    )
    .unwrap()
    .before_first_known(&known);
    let [ScrapedItem::Content(item)] = outcome.items.as_slice() else {
        panic!("expected the usable tail article: {outcome:#?}");
    };
    assert_eq!(item.url, "https://publisher.example/articles/one");
    assert_eq!(outcome.item_errors.len(), 1);
}
