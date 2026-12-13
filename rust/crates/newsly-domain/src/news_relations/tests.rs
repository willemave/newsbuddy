use super::*;

#[test]
fn overflowing_norm_is_not_a_valid_relation_embedding() {
    let result = EmbeddingVectorStore::new(
        2,
        [EmbeddingVector {
            id: "overflow".into(),
            text_sha256: "0".repeat(64),
            vector: vec![f64::MAX, 1.0],
        }],
    );
    assert!(matches!(
        result,
        Err(InvalidEmbeddingBundle::NonFiniteVector { .. })
    ));
}

#[test]
fn production_relation_thresholds_have_one_default_owner() {
    let thresholds = RelationThresholds::default();
    assert!((thresholds.primary - 0.85).abs() < f64::EPSILON);
    assert!((thresholds.secondary - 0.75).abs() < f64::EPSILON);
}

#[test]
fn repeated_paywall_titles_are_low_information() {
    assert!(is_low_information_title(Some(" wsj.com ")));
    assert!(is_low_information_title(Some("Subscribe   to read")));
    assert!(!is_low_information_title(Some("WSJ reports a rate cut")));
}

#[test]
fn exact_identity_bypasses_embeddings_and_title_guards() {
    let exact = RelationExactKey {
        kind: "story".to_owned(),
        value: "https://example.test/story".to_owned(),
    };
    let document = |id| NewsRelationDocument {
        id,
        primary_title: Some("wsj.com".to_owned()),
        related_titles: Vec::new(),
        summary_key_points: Vec::new(),
        summary_text: None,
        article_domain: None,
        source_label: None,
        platform: None,
        exact_relation_key: Some(exact.clone()),
        ingested_at: None,
    };
    let store = EmbeddingVectorStore::new(1, Vec::new()).unwrap();
    let item = document(2);
    let candidates = [document(1)];
    let comparison = RelationComparison::new(&item, &candidates);
    assert!(comparison.embedding_inputs().texts.is_empty());

    let result = comparison
        .score(RelationThresholds::default(), &store)
        .unwrap();
    assert!(matches!(result.path, RelationMatchPath::Exact));
    assert_eq!(result.accepted_ids, vec![1]);
}

#[test]
fn unusable_candidates_cannot_displace_real_evidence_or_own_a_cached_vector() {
    let make = |id, title: &str| NewsRelationDocument {
        id,
        primary_title: Some(title.to_owned()),
        related_titles: Vec::new(),
        summary_key_points: Vec::new(),
        summary_text: Some("Shared summary".into()),
        article_domain: None,
        source_label: None,
        platform: None,
        exact_relation_key: None,
        ingested_at: None,
    };
    let item = make(1, "Court denied access");
    let mut candidates = (2..=13)
        .map(|id| make(id, "Access denied"))
        .collect::<Vec<_>>();
    candidates.push(make(14, "Court limits access"));
    let comparison = RelationComparison::new(&item, &candidates);
    let inputs = comparison.embedding_inputs();
    assert_eq!(inputs.source_ids, [1, 14]);
    assert_eq!(inputs.owners, [1, 1, 14]);
    let vectors = inputs.texts.into_iter().map(|text| EmbeddingVector {
        id: text.id,
        text_sha256: text.text_sha256,
        vector: vec![1.0],
    });
    let store = EmbeddingVectorStore::new(1, vectors).unwrap();
    let result = comparison
        .score(RelationThresholds::default(), &store)
        .unwrap();
    assert_eq!(result.accepted_ids, [14]);
}
