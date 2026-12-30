//! Pure Newsly domain types. This crate has no database or network dependencies.

#![forbid(unsafe_code)]

mod aggregators;
pub use aggregators::{AGGREGATOR_KEY_NAMES, AggregatorKey};
mod chat;
pub use chat::{is_retired_deep_research, is_retired_direct_chat_model};
mod ids;
mod narration;
pub use narration::{
    BriefingNarrationMetadata, BriefingNarrationStyle, InvalidNarrationMetadata, NarrationScope,
    NarrationTier, NewsNarrationWindow,
};
mod news_lens_reclustering;
mod news_relations;
mod ownership;

pub use ids::LeaseToken;
pub use news_lens_reclustering::{
    NewsLensClusterIdentity, NewsLensLineage, NewsLensLineageKind, NewsLensReclusterCluster,
    NewsLensReclusterDiagnostics, NewsLensReclusterExistingCluster, NewsLensReclusterStory,
    NewsLensReclusteringConfig, NewsLensReclusteringError, NewsLensReclusteringInput,
    NewsLensReclusteringPlan, news_embedding_norm, plan_news_lens_reclustering,
};
pub use news_relations::{
    EmbeddingVector, EmbeddingVectorStore, InvalidEmbeddingBundle, NewsRelationAggregate,
    NewsRelationDocument, RelationComparison, RelationDecision, RelationDecisionOutcome,
    RelationEmbeddingInputs, RelationEmbeddingText, RelationExactKey, RelationMatchError,
    RelationMatchPath, RelationMatchResult, RelationThresholds, aggregate_relation_representative,
    can_bridge_relation_clusters, prepare_relation_embedding_texts, related_representatives,
    relation_embedding_key, relation_embedding_norm, relation_match_tokens,
};
pub use ownership::{
    ApplicationSha, InvalidOwnershipValue, OwnershipRecord, OwnershipTarget, OwnershipVersion,
    ReadinessState, ReplicaId, ResourceKey, ResourceKind, RuntimeOwner, TransitionIntent,
    TransitionState,
};

/// Maximum sources reviewed for one new News category proposal.
pub const NEWS_NAMING_SAMPLE_SIZE: usize = 10;

/// Provider-qualified model used to prepare shared news lens inputs.
pub const DEFAULT_LENS_EMBEDDING_MODEL: &str = "openrouter:qwen/qwen3-embedding-8b";

mod text;
pub use text::{hex_encode, sha256_hex, truncate_chars};
