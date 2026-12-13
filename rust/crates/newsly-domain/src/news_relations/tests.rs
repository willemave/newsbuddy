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
    let store = EmbeddingVectorStore::new(
        1,
        [EmbeddingVector {
            id: "unused".to_owned(),
            text_sha256: "0".repeat(64),
            vector: vec![1.0],
        }],
    )
    .unwrap();

    let result = related_representatives(
        &document(2),
        &[document(1)],
        RelationThresholds::default(),
        &store,
    )
    .unwrap();
    assert!(matches!(result.path, RelationMatchPath::Exact));
    assert_eq!(result.accepted_ids, vec![1]);
}
