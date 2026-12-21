use serde_json::json;

use super::{
    ClaimedTask, FinalizationOutcome, MAX_DEFERRAL_SECONDS, MAX_RETRY_DELAY_SECONDS, PayloadError,
    ResolvedFinalization, TaskResult, TaskStatus, TaskType,
};

fn fixture_claim() -> ClaimedTask {
    serde_json::from_value(json!({
        "available_at": "2026-08-30T12:00:01Z",
        "content_id": null,
        "created_at": "2026-08-30T12:00:00Z",
        "executor_namespace": "run_llm_task",
        "executor_runtime": "python",
        "executor_version": 1,
        "id": 41002,
        "lease_expires_at": "2026-08-30T12:01:02Z",
        "lease_token": "00000000-0000-4000-8000-000000000002",
        "locked_at": "2026-08-30T12:00:02Z",
        "locked_by": "fixture-worker",
        "owner_user_id": 51,
        "payload": {"llm_task_id": 8801, "user_id": 51},
        "queue_name": "llm",
        "retry_count": 0,
        "started_at": "2026-08-30T12:00:02Z",
        "status": "processing",
        "task_type": "run_llm_task"
    }))
    .unwrap()
}

#[test]
fn external_retry_and_deferral_delays_are_bounded() {
    let claim = fixture_claim();
    let mut retry = TaskResult::fail(Some("rate limited".to_owned()), true);
    retry.retry_delay_seconds = Some(i64::MAX);
    let resolved = ResolvedFinalization::from_result(&claim, &retry, 3).unwrap();
    assert_eq!(resolved.retry_delay_seconds, Some(MAX_RETRY_DELAY_SECONDS));

    let resolved =
        ResolvedFinalization::from_result(&claim, &TaskResult::defer(i64::MAX), 3).unwrap();
    assert_eq!(resolved.retry_delay_seconds, Some(MAX_DEFERRAL_SECONDS));

    let resolved = ResolvedFinalization::from_result(&claim, &TaskResult::defer(-5), 3).unwrap();
    assert_eq!(resolved.retry_delay_seconds, Some(0));
}

#[test]
fn retry_policy_matches_queue_transition_fixture() {
    let claim: ClaimedTask = serde_json::from_value(json!({
        "available_at": "2026-08-30T12:00:01Z",
        "content_id": null,
        "created_at": "2026-08-30T12:00:00Z",
        "executor_namespace": "run_llm_task",
        "executor_runtime": "python",
        "executor_version": 1,
        "id": 41001,
        "lease_expires_at": "2026-08-30T12:01:02Z",
        "lease_token": "00000000-0000-4000-8000-000000000001",
        "locked_at": "2026-08-30T12:00:02Z",
        "locked_by": "fixture-worker",
        "owner_user_id": 51,
        "payload": {"llm_task_id": 8801, "user_id": 51},
        "queue_name": "llm",
        "retry_count": 0,
        "started_at": "2026-08-30T12:00:02Z",
        "status": "processing",
        "task_type": "run_llm_task"
    }))
    .unwrap();
    let mut result = TaskResult::fail(Some("fixture transient failure".to_owned()), true);
    result.retry_delay_seconds = Some(30);
    let resolved = ResolvedFinalization::from_result(&claim, &result, 3).unwrap();
    assert_eq!(resolved.retry_delay_seconds, Some(30));
    assert_eq!(claim.status, TaskStatus::Processing);
}

#[test]
fn payload_normalization_materializes_server_defaults() {
    let normalized = TaskType::AnalyzeUrl.normalize_payload(None).unwrap();
    assert_eq!(normalized.get("crawl_links"), Some(&json!(false)));
    assert_eq!(normalized.get("subscribe_to_feed"), Some(&json!(false)));
    assert!(!normalized.contains_key("content_id"));
}

#[test]
fn enrich_news_item_article_requires_news_item_id() {
    assert_eq!(
        TaskType::EnrichNewsItemArticle.normalize_payload(None),
        Err(PayloadError::MissingField {
            task_type: TaskType::EnrichNewsItemArticle,
            field: "news_item_id",
        })
    );
}

#[test]
fn enrich_news_item_article_rejects_nonpositive_news_item_id() {
    for news_item_id in [0, -1] {
        let payload = json!({"news_item_id": news_item_id}).as_object().cloned();
        assert_eq!(
            TaskType::EnrichNewsItemArticle.normalize_payload(payload),
            Err(PayloadError::OutOfRange {
                task_type: TaskType::EnrichNewsItemArticle,
                field: "news_item_id",
            })
        );
    }
}

#[test]
fn enrich_news_item_article_accepts_positive_news_item_id() {
    let payload = json!({"news_item_id": 42}).as_object().unwrap().clone();

    assert_eq!(
        TaskType::EnrichNewsItemArticle.normalize_payload(Some(payload.clone())),
        Ok(payload)
    );
}

#[test]
fn enrich_news_item_article_preserves_unexpected_fields() {
    let payload = json!({"news_item_id": 42, "future_field": "value"})
        .as_object()
        .unwrap()
        .clone();

    assert_eq!(
        TaskType::EnrichNewsItemArticle.normalize_payload(Some(payload.clone())),
        Ok(payload)
    );
}

#[test]
fn recluster_news_lenses_requires_a_valid_bounded_window() {
    let valid = json!({
        "user_id": 7,
        "run_id": 11,
        "timezone_revision": 2,
        "local_date": "2026-09-28",
        "timezone": "America/Los_Angeles",
        "window_start_at": "2026-09-28T10:00:00Z",
        "window_end_at": "2026-09-28T12:00:00Z"
    })
    .as_object()
    .unwrap()
    .clone();
    let normalized = TaskType::ReclusterNewsLenses
        .normalize_payload(Some(valid))
        .unwrap();
    assert_eq!(normalized.get("mode"), Some(&json!("shadow")));

    let mut reversed = normalized;
    reversed.insert("window_end_at".to_owned(), json!("2026-09-28T09:00:00Z"));
    assert_eq!(
        TaskType::ReclusterNewsLenses.normalize_payload(Some(reversed)),
        Err(PayloadError::OutOfRange {
            task_type: TaskType::ReclusterNewsLenses,
            field: "window_end_at",
        })
    );
}

#[test]
fn owner_scoped_payloads_reject_nonpositive_user_ids() {
    for user_id in [0, -1] {
        let payload = json!({
            "user_id": user_id,
            "run_id": 11,
            "timezone_revision": 2,
            "local_date": "2026-09-28",
            "timezone": "UTC",
            "window_start_at": "2026-09-28T10:00:00Z",
            "window_end_at": "2026-09-28T12:00:00Z"
        })
        .as_object()
        .cloned();
        assert_eq!(
            TaskType::ReclusterNewsLenses.normalize_payload(payload),
            Err(PayloadError::OutOfRange {
                task_type: TaskType::ReclusterNewsLenses,
                field: "user_id",
            })
        );
    }
}

#[test]
fn generated_queue_transition_cases_match_retry_resolution() {
    let fixture: serde_json::Value = serde_json::from_str(include_str!(
        "../../../../contracts/tasks/queue-transitions.json"
    ))
    .unwrap();
    for case in fixture["cases"].as_array().unwrap() {
        let Some(result) = case.get("result") else {
            continue;
        };
        let claim: ClaimedTask = serde_json::from_value(case["claim"].clone()).unwrap();
        let result: TaskResult = serde_json::from_value(result.clone()).unwrap();
        let resolved = ResolvedFinalization::from_result(&claim, &result, 3).unwrap();
        let expected = &case["expected"];
        let (status, retry_count) = match resolved.outcome {
            FinalizationOutcome::Succeeded => (TaskStatus::Completed, claim.retry_count),
            FinalizationOutcome::Failed => (TaskStatus::Failed, claim.retry_count),
            FinalizationOutcome::Retry => (TaskStatus::Pending, claim.retry_count + 1),
            FinalizationOutcome::Deferred => (TaskStatus::Pending, claim.retry_count),
        };
        assert_eq!(status.as_str(), expected["status"].as_str().unwrap());
        assert_eq!(
            i64::from(retry_count),
            expected["retry_count"].as_i64().unwrap()
        );
        assert_eq!(
            resolved.retry_delay_seconds,
            expected["retry_delay_seconds"].as_i64()
        );
        assert_eq!(
            resolved.outcome == FinalizationOutcome::Deferred,
            expected["deferred"].as_bool().unwrap()
        );
    }
}
