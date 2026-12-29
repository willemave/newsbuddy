use newsly_agent_runtime::AgentRuntimeError;
use rig_core::completion::{AssistantContent, CompletionResponse, Usage};
use rig_core::message::{Reasoning, ReasoningContent};
use serde_json::json;

use super::{
    enforce_request_limit, provider_reported_cost_usd, response_reports_usage,
    transcript::{assistant_content, newsly_assistant_parts},
};

#[test]
fn finite_request_limit_stops_the_rig_loop_at_the_bound() {
    assert!(enforce_request_limit(1, Some(2)).is_ok());
    assert!(matches!(
        enforce_request_limit(2, Some(2)),
        Err(AgentRuntimeError::RequestLimitExceeded)
    ));
}

#[test]
fn absent_request_limit_never_stops_the_rig_loop_by_count() {
    assert!(enforce_request_limit(u32::MAX, None).is_ok());
}

#[test]
fn usage_is_observed_only_for_complete_provider_counters() {
    let valid = CompletionResponse::new(Vec::new(), Usage::default(), "openai")
        .with_raw(json!({"usage": {"input_tokens": 10, "output_tokens": 2, "total_tokens": 12}}));
    let empty = CompletionResponse::new(Vec::new(), Usage::default(), "openai")
        .with_raw(json!({"usage": {}}));
    let openrouter = CompletionResponse::new(Vec::new(), Usage::default(), "openrouter")
        .with_raw(json!({"usage": {"prompt_tokens": 10, "total_tokens": 12}}));
    let malformed = CompletionResponse::new(Vec::new(), Usage::default(), "openrouter")
        .with_raw(json!({"usage": {"prompt_tokens": "10", "total_tokens": 12}}));

    assert!(response_reports_usage(&valid));
    assert!(!response_reports_usage(&empty));
    assert!(response_reports_usage(&openrouter));
    assert!(!response_reports_usage(&malformed));
}

#[test]
fn openrouter_account_charge_is_captured_only_when_finite_and_nonnegative() {
    let charged = CompletionResponse::new(Vec::new(), Usage::default(), "openrouter")
        .with_raw(json!({"usage": {"cost": 0.0042}}));
    let negative = CompletionResponse::new(Vec::new(), Usage::default(), "openrouter")
        .with_raw(json!({"usage": {"cost": -0.0042}}));
    let other_provider = CompletionResponse::new(Vec::new(), Usage::default(), "openai")
        .with_raw(json!({"usage": {"cost": 0.0042}}));

    let cost = provider_reported_cost_usd(&charged).expect("valid account charge");
    assert!((cost - 0.0042).abs() < f64::EPSILON);
    assert_eq!(provider_reported_cost_usd(&negative), None);
    assert_eq!(provider_reported_cost_usd(&other_provider), None);
}

#[test]
fn openrouter_claude_preserves_requested_thinking_and_enforces_privacy() {
    let model = crate::ModelSpec::parse("openrouter:anthropic/claude-sonnet-5.6").unwrap();
    let requested = json!({
        "reasoning": {"enabled": true},
        "provider": {"allow_fallbacks": true, "zdr": false},
        "parallel_tool_calls": false,
    });
    let parameters =
        super::RigAgentEngine::provider_parameters(&model, requested.as_object().unwrap(), false)
            .unwrap();

    assert_eq!(parameters["reasoning"], json!({"enabled": true}));
    assert!(parameters.get("parallel_tool_calls").is_none());
    assert_eq!(
        parameters["provider"],
        crate::openrouter::openrouter_provider_routing()
    );
}

#[test]
fn openrouter_fast_route_preserves_order_and_only_while_locking_privacy() {
    let model = crate::ModelSpec::parse("openrouter:deepseek/deepseek-v4.1-flash-1214").unwrap();
    let requested = json!({
        "provider": {
            "order": ["fireworks/ultrafast", "baseten/fast", "modal/fast"],
            "only": ["fireworks/ultrafast", "baseten/fast", "modal/fast"],
            "allow_fallbacks": true,
            "zdr": false,
        },
        "reasoning": {"enabled": false, "exclude": true},
    });
    let parameters =
        super::RigAgentEngine::provider_parameters(&model, requested.as_object().unwrap(), false)
            .unwrap();

    assert_eq!(
        parameters["provider"],
        crate::openrouter::openrouter_fast_provider_routing()
    );
    assert_eq!(
        parameters["reasoning"],
        json!({"enabled": false, "exclude": true})
    );
}

#[test]
fn other_model_routes_keep_their_reasoning_and_parallel_call_defaults() {
    let requested = serde_json::Map::new();
    for allow_parallel in [false, true] {
        for model in ["openai:gpt-6.2-sol", "openrouter:openai/gpt-6.2-sol"] {
            let model = crate::ModelSpec::parse(model).unwrap();
            let parameters =
                super::RigAgentEngine::provider_parameters(&model, &requested, allow_parallel)
                    .unwrap();
            assert_eq!(parameters["parallel_tool_calls"], json!(allow_parallel));
            if model.provider == crate::ModelProvider::OpenRouter {
                assert_eq!(
                    parameters["reasoning"],
                    json!({"enabled": false, "exclude": true})
                );
            } else {
                assert!(parameters.get("reasoning").is_none());
                assert!(parameters.get("provider").is_none());
            }
        }
    }
}

#[test]
fn reasoning_item_identity_and_order_survive_newsly_transcript_round_trip() {
    let original = vec![AssistantContent::Reasoning(Reasoning {
        id: Some("rs_reasoning_item".to_owned()),
        content: vec![
            ReasoningContent::Summary("short summary".to_owned()),
            ReasoningContent::Encrypted("encrypted payload".to_owned()),
        ],
    })];

    let durable = newsly_assistant_parts(&original);
    let replayed = assistant_content(&durable).expect("durable reasoning should replay");

    assert_eq!(replayed, original);
}
