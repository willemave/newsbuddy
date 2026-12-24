use axum::http::StatusCode;
use newsly_contracts::LlmProvider;

use crate::error::ApiError;

pub(super) fn reject_retired_research(
    provider: Option<LlmProvider>,
    model_hint: Option<&str>,
    request_id: &str,
) -> Result<(), ApiError> {
    if provider == Some(LlmProvider::DeepResearch)
        || newsly_domain::is_retired_deep_research(None, None, model_hint)
    {
        return Err(retired_research(request_id));
    }
    Ok(())
}

pub(super) fn retired_research(request_id: &str) -> ApiError {
    ApiError::new(
        StatusCode::BAD_REQUEST,
        "deep_research_retired",
        "Deep Research has been retired. Start a regular chat to research a topic.",
        request_id,
    )
}

pub(super) fn reject_retired_model_hint(
    provider: Option<LlmProvider>,
    model_hint: Option<&str>,
    request_id: &str,
) -> Result<(), ApiError> {
    let Some(trimmed) = model_hint.map(str::trim).filter(|value| !value.is_empty()) else {
        return Ok(());
    };
    if newsly_domain::is_retired_direct_chat_model(None, Some(trimmed)) {
        return Err(ApiError::validation_message(
            "Direct Google and Anthropic models are retired for chat sessions; use openai or openrouter",
            request_id,
        ));
    }
    let (_, resolved) = resolve_model(provider, Some(trimmed));
    newsly_providers::ModelSpec::parse(&resolved).map_err(|_| {
        ApiError::validation_message(
            "Model hint must resolve to an active openai or openrouter model",
            request_id,
        )
    })?;
    Ok(())
}

pub(super) fn resolve_model(
    provider: Option<LlmProvider>,
    model_hint: Option<&str>,
) -> (&'static str, String) {
    let provider = provider.unwrap_or(LlmProvider::Openai).as_str();
    if let Some(model_hint) = model_hint.map(str::trim).filter(|value| !value.is_empty()) {
        if let Some((prefix, _)) = model_hint.split_once(':') {
            let resolved_provider = match prefix {
                "openai" => "openai",
                "openrouter" => "openrouter",
                _ => provider,
            };
            return (resolved_provider, model_hint.to_owned());
        }
        let target_provider = if provider == "anthropic" {
            "openrouter"
        } else {
            provider
        };
        return (provider, format!("{target_provider}:{model_hint}"));
    }
    let model = match provider {
        "anthropic" => "openrouter:anthropic/claude-opus-5.6",
        "openrouter" => "openrouter:anthropic/claude-sonnet-5.6",
        _ => newsly_db::DEFAULT_CHAT_MODEL,
    };
    (provider, model.to_owned())
}

pub(super) fn reject_retired_direct_session(
    provider: &str,
    model: &str,
    request_id: &str,
) -> Result<(), ApiError> {
    if newsly_domain::is_retired_direct_chat_model(Some(provider), Some(model)) {
        return Err(ApiError::new(
            StatusCode::BAD_REQUEST,
            "provider_retired",
            "This session uses a retired model provider. Switch the session provider or start a new chat.",
            request_id,
        ));
    }
    Ok(())
}

pub(super) fn reject_retired_session(
    provider: &str,
    session_type: Option<&str>,
    model: &str,
    request_id: &str,
) -> Result<(), ApiError> {
    if newsly_domain::is_retired_deep_research(Some(provider), session_type, Some(model)) {
        return Err(retired_research(request_id));
    }
    Ok(())
}
