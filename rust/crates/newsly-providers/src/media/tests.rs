use super::{
    apple_show_id, decode_anchor_redirect, is_apple_podcasts_url, is_terminal_ytdlp_error,
    is_youtube_url, media_extension, percent_decode, reject_html_media,
};
use reqwest::Url;

#[test]
fn html_player_responses_are_rejected_before_download() {
    let mut headers = reqwest::header::HeaderMap::new();
    for value in [
        "text/html; charset=utf-8",
        "Text/HTML",
        "application/xhtml+xml",
    ] {
        headers.insert(reqwest::header::CONTENT_TYPE, value.parse().unwrap());
        assert!(reject_html_media(&headers).is_err());
    }
    for value in ["audio/mpeg", "application/octet-stream", "video/mp4"] {
        headers.insert(reqwest::header::CONTENT_TYPE, value.parse().unwrap());
        assert!(reject_html_media(&headers).is_ok());
    }
    headers.clear();
    assert!(reject_html_media(&headers).is_ok());
}

#[test]
fn parses_apple_show_ids_and_audio_extensions() {
    let url =
        Url::parse("https://podcasts.apple.com/us/podcast/example/id123456789?i=1000123456789")
            .unwrap();
    assert_eq!(apple_show_id(&url).as_deref(), Some("123456789"));
    assert!(is_apple_podcasts_url(url.as_str()));
    assert_eq!(
        media_extension("https://cdn.example.test/audio.M4A?x=1"),
        "m4a"
    );
}

#[test]
fn decodes_anchor_redirects_and_classifies_terminal_provider_errors() {
    assert_eq!(
        percent_decode("https%3A%2F%2Fcdn.example.test%2Faudio.mp3").unwrap(),
        "https://cdn.example.test/audio.mp3"
    );
    assert_eq!(
        decode_anchor_redirect(
            "https://anchor.fm/s/show/https%3A%2F%2Fcdn.example.test%2Faudio.mp3"
        )
        .unwrap(),
        "https://cdn.example.test/audio.mp3"
    );
    assert!(is_terminal_ytdlp_error("Video unavailable"));
    assert!(!is_terminal_ytdlp_error("temporary network failure"));
}

#[test]
fn recognizes_only_supported_youtube_video_shapes() {
    assert!(is_youtube_url("https://youtu.be/abc"));
    assert!(is_youtube_url("https://www.youtube.com/watch?v=abc"));
    assert!(is_youtube_url("https://youtube.com/shorts/abc"));
    assert!(!is_youtube_url("https://youtube.com/channel/abc"));
    assert!(!is_youtube_url("https://youtu.be/"));
}

fn episode_document(body: &[u8]) -> crate::public_http::PublicDocument {
    crate::public_http::PublicDocument {
        effective_url: newsly_extraction::PublicUrl::parse(
            "https://publisher.example/new/feed.xml",
        )
        .unwrap(),
        body: body.to_vec(),
    }
}

#[test]
fn apple_episode_audio_matching_preserves_non_latin_title_identity() {
    let feed = r#"<rss version="2.0"><channel><title>Show</title>
        <item><title>量子物理</title><enclosure url="https://cdn.example/wrong.mp3" type="audio/mpeg"/></item>
        <item><title>人工智能</title><enclosure url="https://cdn.example/right.mp3" type="audio/mpeg"/></item>
    </channel></rss>"#;
    assert_eq!(
        super::resolve_feed_audio(&episode_document(feed.as_bytes()), "人工智能")
            .unwrap()
            .as_deref(),
        Some("https://cdn.example/right.mp3")
    );
    assert_eq!(
        super::resolve_feed_audio(&episode_document(feed.as_bytes()), "经济发展").unwrap(),
        None
    );
}

#[test]
fn apple_episode_audio_matching_rejects_empty_title_evidence() {
    let feed = br#"<rss version="2.0"><channel><title>Show</title>
        <item><title>?!</title><enclosure url="https://cdn.example/wrong.mp3" type="audio/mpeg"/></item>
    </channel></rss>"#;
    for title in ["", "?!", "the and of"] {
        assert_eq!(
            super::resolve_feed_audio(&episode_document(feed), title).unwrap(),
            None,
            "{title}"
        );
    }
}

#[test]
fn apple_episode_audio_matching_retains_case_insensitive_and_fuzzy_matches() {
    let feed = br#"<rss version="2.0"><channel><title>Show</title>
        <item><title>Building reliable distributed systems with Alice</title><enclosure url="https://cdn.example/right.mp3" type="audio/mpeg"/></item>
    </channel></rss>"#;
    for title in [
        "BUILDING RELIABLE DISTRIBUTED SYSTEMS WITH ALICE",
        "Building reliable distributed systems (interview)",
    ] {
        assert_eq!(
            super::resolve_feed_audio(&episode_document(feed), title)
                .unwrap()
                .as_deref(),
            Some("https://cdn.example/right.mp3"),
            "{title}"
        );
    }
}

#[test]
fn apple_episode_audio_matching_distinguishes_cyrillic_words_with_shared_digits() {
    let feed = r#"<rss version="2.0"><channel><title>Show</title>
        <item><title>Глава 12</title><enclosure url="https://cdn.example/wrong.mp3" type="audio/mpeg"/></item>
        <item><title>Выпуск 12</title><enclosure url="https://cdn.example/right.mp3" type="audio/mpeg"/></item>
    </channel></rss>"#;
    assert_eq!(
        super::resolve_feed_audio(&episode_document(feed.as_bytes()), "ВЫПУСК 12")
            .unwrap()
            .as_deref(),
        Some("https://cdn.example/right.mp3")
    );
}

#[test]
fn apple_episode_audio_matching_does_not_infer_identity_from_only_mixed_script_overlap() {
    let feed = r#"<rss version="2.0"><channel><title>Show</title>
        <item><title>EP12 人工智能｜嘉宾张三</title><enclosure url="https://cdn.example/episode.mp3" type="audio/mpeg"/></item>
    </channel></rss>"#;
    // Two shared tokens do not meet the existing fuzzy threshold of three.
    assert_eq!(
        super::resolve_feed_audio(&episode_document(feed.as_bytes()), "EP12 人工智能").unwrap(),
        None
    );
}

#[test]
fn apple_episode_audio_resolves_relative_enclosures_after_redirects() {
    let feed = br##"<rss version="2.0"><channel><title>Show</title>
        <item><title>Episode twenty</title><enclosure url="#episode" type="audio/mpeg"/></item>
        <item><title>Episode twenty</title><enclosure url="episodes/20.mp3" type="audio/mpeg"/></item>
    </channel></rss>"##;
    assert_eq!(
        super::resolve_feed_audio(&episode_document(feed), "Episode twenty")
            .unwrap()
            .as_deref(),
        Some("https://publisher.example/new/episodes/20.mp3")
    );
}
