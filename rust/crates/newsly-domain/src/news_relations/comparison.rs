use super::{
    EmbeddingVectorStore, ItemViews, NewsRelationDocument, PrefilteredCandidate,
    RelationDecisionOutcome, RelationEmbeddingText, RelationMatchError, RelationMatchPath,
    RelationMatchResult, RelationThresholds, clean_optional, compare_optional_time,
    content_matching_text, empty_result, is_low_information_title, provenance_matching_text,
    relation_match_tokens, score_candidate, semantic_prefilter, title_matching_text,
    unique_embedding_texts, validate_candidate_ids,
};
use std::collections::HashSet;

/// Select once per snapshot so preparation and scoring see the same candidates.
#[derive(Debug)]
pub struct RelationComparison<'a> {
    item: &'a NewsRelationDocument,
    candidates: &'a [NewsRelationDocument],
    selection: Selection<'a>,
}

#[derive(Debug)]
enum Selection<'a> {
    Complete(RelationMatchResult),
    Semantic {
        item_tokens: HashSet<String>,
        ranked: Vec<PrefilteredCandidate<'a>>,
    },
}

/// Each unique text belongs to its first source. Any selected source may
/// already hold a cached copy, even when another source supplied it first.
#[derive(Debug, Default)]
pub struct RelationEmbeddingInputs {
    pub texts: Vec<RelationEmbeddingText>,
    pub owners: Vec<i64>,
    pub source_ids: Vec<i64>,
}

impl<'a> RelationComparison<'a> {
    pub fn new(item: &'a NewsRelationDocument, candidates: &'a [NewsRelationDocument]) -> Self {
        Self {
            item,
            candidates,
            selection: select(item, candidates),
        }
    }

    pub fn embedding_inputs(&self) -> RelationEmbeddingInputs {
        let Selection::Semantic { ranked, .. } = &self.selection else {
            return RelationEmbeddingInputs::default();
        };
        let documents = ranked.iter().map(|candidate| candidate.document);
        let source_ids = std::iter::once(self.item.id)
            .chain(documents.clone().map(|document| document.id))
            .collect();
        let (owners, texts) = unique_embedding_texts(self.item, documents).unzip();
        RelationEmbeddingInputs {
            texts,
            owners,
            source_ids,
        }
    }

    /// Score only the candidates selected for this immutable comparison.
    ///
    /// # Errors
    /// Returns an error for invalid thresholds, duplicate IDs or missing vectors.
    pub fn score(
        self,
        thresholds: RelationThresholds,
        embeddings: &EmbeddingVectorStore,
    ) -> Result<RelationMatchResult, RelationMatchError> {
        let thresholds = thresholds.validate()?;
        validate_candidate_ids(self.candidates)?;
        let (item_tokens, prefiltered) = match self.selection {
            Selection::Complete(result) => return Ok(result),
            Selection::Semantic {
                item_tokens,
                ranked,
            } => (item_tokens, ranked),
        };
        let item = self.item;
        let item_views = ItemViews {
            title: title_matching_text(item),
            content: content_matching_text(item),
            provenance: provenance_matching_text(item),
            title_variants: clean_optional(item.primary_title.as_deref())
                .into_iter()
                .collect(),
            tokens: item_tokens,
        };
        let mut decisions = Vec::with_capacity(prefiltered.len());
        let mut accepted = Vec::new();

        for candidate in prefiltered {
            let decision = score_candidate(item, &item_views, &candidate, thresholds, embeddings)?;
            if matches!(
                decision.outcome,
                RelationDecisionOutcome::PrimaryAccepted
                    | RelationDecisionOutcome::SecondaryAccepted
            ) {
                accepted.push((
                    decision.combined_score,
                    candidate.document.ingested_at,
                    candidate.document.id,
                ));
            }
            decisions.push(decision);
        }

        accepted.sort_by(|left, right| {
            right
                .0
                .total_cmp(&left.0)
                .then_with(|| compare_optional_time(left.1, right.1))
                .then_with(|| left.2.cmp(&right.2))
        });

        Ok(RelationMatchResult {
            item_id: item.id,
            item_title: clean_optional(item.primary_title.as_deref()),
            candidate_count: self.candidates.len(),
            path: RelationMatchPath::Embedding,
            decisions,
            accepted_ids: accepted.into_iter().map(|entry| entry.2).collect(),
        })
    }
}

fn select<'a>(
    item: &NewsRelationDocument,
    candidates: &'a [NewsRelationDocument],
) -> Selection<'a> {
    let exact = item
        .exact_relation_key
        .as_ref()
        .map_or_else(Vec::new, |key| {
            candidates
                .iter()
                .filter(|candidate| candidate.exact_relation_key.as_ref() == Some(key))
                .map(|candidate| candidate.id)
                .collect::<Vec<_>>()
        });
    if !exact.is_empty() {
        return Selection::Complete(RelationMatchResult {
            item_id: item.id,
            item_title: clean_optional(item.primary_title.as_deref()),
            candidate_count: exact.len(),
            path: RelationMatchPath::Exact,
            decisions: Vec::new(),
            accepted_ids: exact,
        });
    }

    if candidates.is_empty() {
        return Selection::Complete(empty_result(item, 0, RelationMatchPath::NoCandidates));
    }

    if is_low_information_title(item.primary_title.as_deref()) {
        return Selection::Complete(empty_result(
            item,
            candidates.len(),
            RelationMatchPath::PrefilterEmpty,
        ));
    }

    let item_tokens = relation_match_tokens(item.primary_title.as_deref().unwrap_or_default());
    let prefiltered = semantic_prefilter(item, candidates, &item_tokens);
    if prefiltered.is_empty() {
        return Selection::Complete(empty_result(
            item,
            candidates.len(),
            RelationMatchPath::PrefilterEmpty,
        ));
    }

    Selection::Semantic {
        item_tokens,
        ranked: prefiltered,
    }
}
