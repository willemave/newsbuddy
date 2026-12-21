//! External provider adapters.
//!
//! This crate intentionally has no dependency on `newsly-db`; provider calls operate on owned
//! work plans and return owned outcomes. Rig and `async-openai` stay private implementation
//! details and never appear in the public API or durable Newsly records.

#![forbid(unsafe_code)]

mod agent_support;
mod audio_episode;
mod briefing_composition;
mod briefing_dig;
mod content_analysis;
mod content_misc;
mod discussion_fetch;
mod elevenlabs;
mod exa;
mod feed_document;
mod feed_validation;
mod image_generation;
mod media;
mod model;
mod news_categories;
mod news_filter;
mod news_item;
mod object_storage;
mod onboarding_flow;
mod openai_transcription;
mod openrouter;
mod openrouter_decisions;
mod openrouter_embeddings;
mod podcast_directory;
mod provider_env;
mod public_http;
mod public_web;
mod rig_engine;
mod scraping;
mod site_favicon;
mod source_resolution;
mod summarization;
mod token_cipher;
mod x_oauth;
mod x_sync;

pub(crate) enum BoundedBodyError {
    Transport(reqwest::Error),
    TooLarge(usize),
}

pub(crate) async fn read_bounded_response_bytes(
    mut response: reqwest::Response,
    max_bytes: usize,
) -> Result<Vec<u8>, BoundedBodyError> {
    if let Some(len) = response.content_length()
        && usize::try_from(len).is_ok_and(|value| value > max_bytes)
    {
        return Err(BoundedBodyError::TooLarge(
            usize::try_from(len).unwrap_or(usize::MAX),
        ));
    }
    let mut bytes = Vec::new();
    while let Some(chunk) = response
        .chunk()
        .await
        .map_err(BoundedBodyError::Transport)?
    {
        let next_len = bytes.len().saturating_add(chunk.len());
        if next_len > max_bytes {
            return Err(BoundedBodyError::TooLarge(next_len));
        }
        bytes.extend_from_slice(&chunk);
    }
    Ok(bytes)
}

pub use audio_episode::{
    AudioEpisodeGateway, AudioEpisodeGatewayConfig, AudioEpisodeGatewayError, AudioEpisodeScript,
    AudioEpisodeSpeaker, AudioEpisodeTtsChunkUsage, AudioEpisodeTtsUsageObserver, AudioEpisodeTurn,
    GeneratedAudioEpisodeScript, SynthesizedDialogue,
};
pub use briefing_composition::{
    BRIEFING_LENS_NAMING_MAX_CATEGORIES, BRIEFING_LENS_NAMING_MAX_INPUT_BYTES,
    BRIEFING_LENS_NAMING_MAX_OUTPUT_TOKENS, BRIEFING_LENS_NAMING_MAX_STORIES_PER_CATEGORY,
    BriefingCompositionGateway, BriefingCompositionGatewayError, BriefingCompositionRequest,
    BriefingCompositionSource, BriefingEmbeddingBatch, BriefingLayoutRejection, BriefingLensName,
    BriefingLensNamingBatch, BriefingLensNamingBatchRequest, BriefingLensNamingCategory,
    BriefingLensNamingResult, BriefingLensNamingStory, GeneratedBriefingLayout,
    GeneratedBriefingLensName, GeneratedBriefingLensNamingBatch,
    briefing_composition_response_contract,
};
pub use briefing_dig::{
    BriefingDigGateway, BriefingDigGatewayError, BriefingDigSummary, BriefingWebSearchOutcome,
    BriefingWebSearchResult,
};
pub use content_analysis::{
    AnalyzedContentType, ContentAnalysisGateway, ContentAnalysisGatewayError,
    ContentAnalysisResult, GeneratedContentAnalysis, InstructionLink, InstructionResult,
};
pub use content_misc::{
    ContentMiscGateway, ContentMiscGatewayError, DiscussionCommentHit, DiscussionLinkHit,
    DiscussionRefreshResult, DiscussionSummaryArtifact, DiscussionSummaryComment,
    DiscussionSummaryLink, DiscussionSummaryTopic, DiscussionThreadHit, FeedDiscoveryHit,
    GeneratedDiscussionSummary, GeneratedTweetSuggestion, GeneratedTweetSuggestions,
    PodcastEpisodeHit, SynthesizedNarration,
};
pub use discussion_fetch::{
    hacker_news_discussion_id, infer_discussion_platform, normalize_discussion_external_id,
    normalize_discussion_http_url, normalize_reddit_discussion_url, reddit_discussion_id,
};
pub use exa::ExaSearchUsage;
pub use feed_validation::{
    FeedPublishedItem, FeedPublishingActivity, FeedValidationError, FeedValidator, ValidatedFeed,
    ValidatedFeedFormat, ValidatedSharedItem, ValidatedSharedTarget,
};
pub use image_generation::{
    DEFAULT_SITE_FAVICON_MODEL, GeneratedImage, GoogleImageAuth, ImageGenerationError,
    ImageGenerationGateway, ImageGenerationUsage, ImageGenerationUsageObserver,
    InfographicProvider, InfographicSubject,
};
pub use media::{
    ApplePodcastResolution, DownloadedMedia, MediaGateway, MediaGatewayConfig, MediaGatewayError,
    YtDlpTarget, is_apple_podcasts_url, is_terminal_ytdlp_error, is_youtube_url,
};
pub use model::{ModelProvider, ModelSpec, ModelSpecError, ProviderCredentials};
pub use news_categories::{
    NEWS_CATEGORY_REQUEST_MODEL, NEWS_CATEGORY_RESPONSE_MODEL, NewsCategory, NewsCategoryDecision,
    NewsCategoryGateway, NewsCategoryGatewayError, NewsCategoryInput,
};
pub use news_filter::{
    NEWS_FILTER_REQUEST_MODEL, NEWS_FILTER_RESPONSE_MODEL, NewsFilterAttempt, NewsFilterChoice,
    NewsFilterDecision, NewsFilterGateway, NewsFilterGatewayError, NewsFilterInput,
    NewsFilterProbabilities, NewsFilterUsage,
};
pub use news_item::{
    EmbeddingBatch, GeneratedNewsSummary, LinkCandidate, NewsItemGateway, NewsItemGatewayError,
    NewsSummary, RelevantLink, RelevantLinkCategory, SelectedRelevantLinks,
};
pub use onboarding_flow::{
    OnboardingAudioLane, OnboardingAudioPlan, OnboardingDiscoveryOutcome, OnboardingDiscoverySeeds,
    OnboardingExaUsage, OnboardingGateway, OnboardingGatewayError, OnboardingLaneTarget,
    OnboardingSuggestionSeed,
};
pub use openai_transcription::{
    AudioDurationSource, OpenAiTranscriptionError, OpenAiTranscriptionGateway,
    TranscriptionChunkUsage, TranscriptionResult, TranscriptionUsageObserver,
};
pub use rig_engine::RigAgentEngine;
pub use scraping::{
    FeedHead, FeedScrapeTarget, RedditScrapeTarget, ScrapeFailure, ScrapeGateway,
    ScrapeGatewayError, ScrapeProviderOutcome, ScrapedContentItem, ScrapedItem, ScrapedNewsItem,
    normalize_feed_head,
};
pub use site_favicon::{fetch_direct_favicon_candidates, fetch_google_favicon_fallback};
pub use summarization::{
    ArtifactAsk, ArtifactKeyPoint, ArtifactQuote, ArtifactType, FeedPreview,
    GeneratedLongformSummary, LongformArtifactBody, LongformArtifactEnvelope, SelectionTrace,
    SourceContext, SummarizationGateway, SummarizationGatewayError, SummarizationSource,
};
pub use token_cipher::{IntegrationTokenCipher, IntegrationTokenCipherError};
pub use x_oauth::{
    X_DEFAULT_SCOPES, XAuthenticatedUser, XOAuthGateway, XOAuthGatewayError, XOAuthToken,
};
pub use x_sync::{
    XBookmarksPage, XLookupGateway, XSyncGateway, XSyncGatewayError, XSyncToken, XSyncUser, XTweet,
};
pub mod briefing_links;

pub use object_storage::{
    LocalStorageError, delete_local_object, is_safe_object_key, is_safe_storage_root,
    path_to_object_key,
};

pub use object_storage::{ObjectStorageBackend, ObjectStorageConfigError, ObjectStorageOpError};

pub use object_storage::{LocalObjectSlice, MAX_SOURCE_BODY_BYTES, read_local_object};

pub use public_web::{PublicWebLink, PublicWebPage, PublicWebPageError, read_public_web_page};
pub use source_resolution::{
    ResolvedFeed, SourceKind, SourceResolution, SourceResolutionError, SourceResolutionStatus,
    SourceResolver,
};
