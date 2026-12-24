/// Historical Deep Research sessions remain readable, but cannot accept new work.
pub fn is_retired_deep_research(
    provider: Option<&str>,
    session_type: Option<&str>,
    model: Option<&str>,
) -> bool {
    [provider, session_type]
        .into_iter()
        .flatten()
        .any(|value| value.trim().eq_ignore_ascii_case("deep_research"))
        || model.is_some_and(|value| {
            let normalized = value.trim().to_ascii_lowercase();
            normalized.starts_with("deep_research:") || normalized.contains("deep-research")
        })
}

/// Historical Google or direct-Anthropic chat sessions remain readable in history,
/// but must be switched to a current provider before accepting new messages.
pub fn is_retired_direct_chat_model(provider: Option<&str>, model: Option<&str>) -> bool {
    let provider_is_google = provider.is_some_and(|value| {
        let normalized = value.trim().to_ascii_lowercase();
        normalized == "google" || normalized == "google-gla"
    });
    let model_is_retired = model.is_some_and(|value| {
        let normalized = value.trim().to_ascii_lowercase();
        normalized.starts_with("google:")
            || normalized.starts_with("google-gla:")
            || normalized.starts_with("gemini-")
            || normalized == "gemini"
            || normalized.starts_with("anthropic:")
            || normalized.starts_with("claude-")
    });
    provider_is_google || model_is_retired
}

#[cfg(test)]
mod tests {
    use super::{is_retired_deep_research, is_retired_direct_chat_model};

    #[test]
    fn historical_research_markers_are_case_and_whitespace_insensitive() {
        for (provider, session_type, model) in [
            (Some(" Deep_Research\n"), None, None),
            (None, Some(" DEEP_RESEARCH "), None),
            (
                Some("openai"),
                Some("knowledge_chat"),
                Some("openai:o4-mini-deep-research"),
            ),
            (
                None,
                None,
                Some(" OPENAI:O4-MINI-DEEP-RESEARCH-2025-06-26 "),
            ),
            (None, None, Some(" DEEP_RESEARCH:o4-mini ")),
        ] {
            assert!(is_retired_deep_research(provider, session_type, model));
        }
    }

    #[test]
    fn regular_chat_models_remain_writable() {
        assert!(!is_retired_deep_research(None, None, None));
        assert!(!is_retired_deep_research(
            Some(" OpenAI "),
            Some("knowledge_chat"),
            Some("openai:gpt-6.2-sol"),
        ));
        assert!(!is_retired_direct_chat_model(
            Some("openai"),
            Some("openai:gpt-6.2-sol"),
        ));
        assert!(!is_retired_direct_chat_model(
            Some("anthropic"),
            Some("openrouter:anthropic/claude-opus-5.6"),
        ));
    }

    #[test]
    fn historical_google_and_direct_anthropic_models_are_flagged_retired() {
        for (provider, model) in [
            (Some("google"), Some("google-gla:gemini-3-pro-preview")),
            (Some("openai"), Some("google:gemini-3-pro")),
            (
                Some("anthropic"),
                Some("anthropic:claude-opus-4-5-20251101"),
            ),
            (Some("anthropic"), Some("claude-sonnet-4-5-20250929")),
        ] {
            assert!(is_retired_direct_chat_model(provider, model));
        }
    }
}
