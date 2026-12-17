use super::trim_history_to_token_budget;
use newsly_agent_runtime::{NewslyMessage, NewslyTranscript};
use serde_json::{Value, json};

fn message(role: &str, direction: &str, part: Value) -> NewslyMessage {
    serde_json::from_value(json!({
        "created_at":"2026-12-10T00:00:00Z",
        "role": role,
        "parts":[{"direction": direction, "part": part}],
    }))
    .unwrap()
}

#[test]
fn keeps_only_contiguous_whole_turns_including_user_role_tool_results() {
    let transcript = NewslyTranscript {
        messages: vec![
            message(
                "assistant",
                "assistant",
                json!({"kind":"text","text":"Earlier"}),
            ),
            message(
                "user",
                "request",
                json!({"kind":"text","text":"Big".repeat(2000)}),
            ),
            message("user", "request", json!({"kind":"text","text":"世界"})),
            message(
                "assistant",
                "assistant",
                json!({
                    "kind":"tool_call","tool_call_id":"call","tool_name":"lookup","arguments":{}
                }),
            ),
            message(
                "user",
                "request",
                json!({
                    "kind":"tool_result","tool_call_id":"call","tool_name":"lookup","content":42,"is_error":false
                }),
            ),
            message(
                "assistant",
                "assistant",
                json!({"kind":"text","text":"Answer"}),
            ),
        ],
        ..NewslyTranscript::default()
    };
    let cost = |messages: &[NewslyMessage]| {
        serde_json::to_string(messages)
            .unwrap()
            .chars()
            .count()
            .div_ceil(4)
    };
    let trim = |budget| {
        trim_history_to_token_budget(&transcript, budget)
            .unwrap()
            .messages
    };
    let latest = &transcript.messages[2..];
    let exact = cost(latest);
    let prefix = cost(&transcript.messages[..1]);
    assert!(trim(0).is_empty());
    assert!(trim(exact - 1).is_empty());
    assert_eq!(trim(exact), latest);
    assert_eq!(trim(exact + prefix), latest);
    assert_eq!(
        trim(exact + cost(&transcript.messages[1..2]) + prefix),
        transcript.messages
    );
}
