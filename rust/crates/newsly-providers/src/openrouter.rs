use serde_json::{Map, Value, json};

use crate::{ModelProvider, ModelSpec};

/// Default fast `OpenRouter` model for interactive onboarding and search-loop workloads.
pub(crate) const DEFAULT_FAST_SEARCH_MODEL: &str = "openrouter:deepseek/deepseek-v4.1-flash-1214";

/// Preferred ZDR high-throughput `OpenRouter` endpoints for `DEFAULT_FAST_SEARCH_MODEL`.
/// `fireworks/ultrafast` is primary; `baseten/fast` and `modal/fast` provide bounded
/// fast-tier failover without relaxing ZDR, `data_collection: deny`, or `require_parameters`.
pub(crate) const FAST_SEARCH_PROVIDER_ORDER: &[&str] =
    &["fireworks/ultrafast", "baseten/fast", "modal/fast"];

/// Fixed `OpenRouter` routing policy for requests containing user data.
pub(crate) fn openrouter_provider_routing() -> Value {
    json!({
        "allow_fallbacks": false,
        "require_parameters": true,
        "data_collection": "deny",
        "zdr": true,
        "sort": "throughput",
    })
}

/// Fixed `OpenRouter` routing policy pinned to fast ZDR endpoints in explicit priority order.
pub(crate) fn openrouter_fast_provider_routing() -> Value {
    let requested = json!({
        "order": FAST_SEARCH_PROVIDER_ORDER,
        "only": FAST_SEARCH_PROVIDER_ORDER,
    });
    merge_openrouter_provider_routing(requested.as_object())
}

/// Fixed `OpenRouter` routing and default reasoning parameters for agent requests.
pub(crate) fn openrouter_request_parameters() -> Map<String, Value> {
    json!({
        "provider": openrouter_provider_routing(),
        "reasoning": {
            "enabled": false,
            "exclude": true,
        },
    })
    .as_object()
    .expect("fixed OpenRouter request parameters are an object")
    .clone()
}

/// Returns fast-provider `OpenRouter` parameters only when `model_spec` targets the default
/// `DeepSeek` 1214 model, so an explicit env override to another model is never pinned to
/// `DeepSeek`-specific endpoint tags.
pub(crate) fn fast_search_provider_parameters(model_spec: &ModelSpec) -> Map<String, Value> {
    let default_model = DEFAULT_FAST_SEARCH_MODEL
        .strip_prefix("openrouter:")
        .expect("default fast search model uses openrouter prefix");
    if model_spec.provider == ModelProvider::OpenRouter && model_spec.model == default_model {
        return json!({
            "provider": openrouter_fast_provider_routing(),
            "reasoning": {
                "enabled": false,
                "exclude": true,
            },
        })
        .as_object()
        .expect("fast OpenRouter request parameters are an object")
        .clone();
    }
    Map::new()
}

/// Merges safe caller-supplied `OpenRouter` endpoint preferences (`order`, `only`) into the
/// immutable privacy/ZDR routing policy. Privacy controls (`zdr`, `data_collection`,
/// `require_parameters`, `allow_fallbacks`) can never be weakened by callers.
pub(crate) fn merge_openrouter_provider_routing(requested: Option<&Map<String, Value>>) -> Value {
    let mut policy = openrouter_provider_routing()
        .as_object()
        .expect("openrouter provider routing is an object")
        .clone();
    let Some(requested) = requested else {
        return Value::Object(policy);
    };
    if let Some(order) = non_empty_string_list(requested.get("order")) {
        policy.insert("order".to_owned(), Value::Array(order));
        // OpenRouter honors explicit provider priority order directly without throughput re-sorting.
        policy.remove("sort");
    }
    if let Some(only) = non_empty_string_list(requested.get("only")) {
        policy.insert("only".to_owned(), Value::Array(only));
    }
    Value::Object(policy)
}

fn non_empty_string_list(value: Option<&Value>) -> Option<Vec<Value>> {
    let items = value?.as_array()?;
    let cleaned = items
        .iter()
        .filter_map(Value::as_str)
        .map(str::trim)
        .filter(|item| !item.is_empty())
        .map(|item| Value::String(item.to_owned()))
        .collect::<Vec<_>>();
    (!cleaned.is_empty()).then_some(cleaned)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fixed_request_parameters_match_the_previous_rig_serialization() {
        assert_eq!(
            Value::Object(openrouter_request_parameters()),
            json!({
                "provider": {
                    "allow_fallbacks": false,
                    "require_parameters": true,
                    "data_collection": "deny",
                    "zdr": true,
                    "sort": "throughput",
                },
                "reasoning": {
                    "enabled": false,
                    "exclude": true,
                },
            })
        );
    }

    #[test]
    fn embedding_routing_contains_only_provider_parameters() {
        let provider = openrouter_provider_routing();
        assert_eq!(provider["zdr"], json!(true));
        assert_eq!(provider["data_collection"], json!("deny"));
        assert!(provider.get("provider").is_none());
        assert!(provider.get("reasoning").is_none());
    }

    #[test]
    fn fast_search_parameters_pin_fireworks_ultrafast_only_for_deepseek_1214() {
        let deepseek = ModelSpec::parse(DEFAULT_FAST_SEARCH_MODEL).unwrap();
        let params = fast_search_provider_parameters(&deepseek);
        assert_eq!(
            Value::Object(params),
            json!({
                "provider": {
                    "order": ["fireworks/ultrafast", "baseten/fast", "modal/fast"],
                    "only": ["fireworks/ultrafast", "baseten/fast", "modal/fast"],
                    "allow_fallbacks": false,
                    "require_parameters": true,
                    "data_collection": "deny",
                    "zdr": true,
                },
                "reasoning": {
                    "enabled": false,
                    "exclude": true,
                },
            })
        );

        let override_claude = ModelSpec::parse("openrouter:anthropic/claude-sonnet-5.6").unwrap();
        assert!(fast_search_provider_parameters(&override_claude).is_empty());

        let override_openai = ModelSpec::parse("openai:gpt-6-luna").unwrap();
        assert!(fast_search_provider_parameters(&override_openai).is_empty());
    }

    #[test]
    fn merge_routing_preserves_order_and_only_while_locking_privacy() {
        let requested = json!({
            "order": ["fireworks/ultrafast", "baseten/fast"],
            "only": ["fireworks/ultrafast", "baseten/fast"],
            "allow_fallbacks": true,
            "zdr": false,
            "data_collection": "allow",
        });
        let merged = merge_openrouter_provider_routing(requested.as_object());
        assert_eq!(
            merged,
            json!({
                "order": ["fireworks/ultrafast", "baseten/fast"],
                "only": ["fireworks/ultrafast", "baseten/fast"],
                "allow_fallbacks": false,
                "require_parameters": true,
                "data_collection": "deny",
                "zdr": true,
            })
        );
    }
}
