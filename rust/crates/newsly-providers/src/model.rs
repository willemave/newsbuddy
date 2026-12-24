use std::fmt::{self, Debug, Formatter};

use secrecy::SecretString;
use serde::{Deserialize, Serialize};
use thiserror::Error;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ModelProvider {
    OpenAi,
    OpenRouter,
}

impl ModelProvider {
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::OpenAi => "openai",
            Self::OpenRouter => "openrouter",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ModelSpec {
    pub provider: ModelProvider,
    pub model: String,
}

impl ModelSpec {
    /// Parses a canonical or provider-inferred model specification.
    ///
    /// # Errors
    ///
    /// Returns an error when the provider or model component is empty, retired, or unsupported.
    pub fn parse(value: &str) -> Result<Self, ModelSpecError> {
        let value = value.trim();
        if value.is_empty() {
            return Err(ModelSpecError::Empty);
        }
        let (provider, model) = match value.split_once(':') {
            Some(("openai", model)) => (ModelProvider::OpenAi, model),
            Some(("openrouter", model)) => (ModelProvider::OpenRouter, model),
            Some(("anthropic", _)) => {
                return Err(ModelSpecError::RetiredProvider("anthropic".to_owned()));
            }
            Some(("google" | "google-gla", _)) => {
                return Err(ModelSpecError::RetiredProvider("google".to_owned()));
            }
            Some((provider, _)) => {
                return Err(ModelSpecError::UnknownProvider(provider.to_owned()));
            }
            None if value.starts_with("gpt-") || value.starts_with("o3") => {
                (ModelProvider::OpenAi, value)
            }
            None if value.starts_with("claude-") => {
                return Err(ModelSpecError::RetiredProvider("anthropic".to_owned()));
            }
            None if value.starts_with("gemini-") => {
                return Err(ModelSpecError::RetiredProvider("google".to_owned()));
            }
            None => return Err(ModelSpecError::MissingProvider(value.to_owned())),
        };
        let model = model.trim();
        if model.is_empty() {
            return Err(ModelSpecError::MissingModel);
        }
        Ok(Self {
            provider,
            model: model.to_owned(),
        })
    }

    pub fn canonical(&self) -> String {
        format!("{}:{}", self.provider.as_str(), self.model)
    }
}

#[derive(Clone)]
pub struct ProviderCredentials {
    pub openai: Option<SecretString>,
    pub openrouter: Option<SecretString>,
}

impl ProviderCredentials {
    pub fn from_env() -> Self {
        Self::from_lookup(|name| std::env::var(name).ok())
    }

    fn from_lookup(lookup: impl Fn(&str) -> Option<String>) -> Self {
        let secret = |name| {
            lookup(name)
                .map(|value| value.trim().to_owned())
                .filter(|value| !value.is_empty())
                .map(SecretString::from)
        };
        Self {
            openai: secret("OPENAI_API_KEY"),
            openrouter: secret("OPENROUTER_API_KEY"),
        }
    }

    pub fn key_for(&self, provider: ModelProvider) -> Option<&SecretString> {
        match provider {
            ModelProvider::OpenAi => self.openai.as_ref(),
            ModelProvider::OpenRouter => self.openrouter.as_ref(),
        }
    }
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;

    use secrecy::ExposeSecret;

    use super::*;

    #[test]
    fn credentials_trim_active_provider_keys_and_ignore_blank_values() {
        let values = HashMap::from([
            ("OPENAI_API_KEY", " openai "),
            ("OPENROUTER_API_KEY", "   "),
            ("GOOGLE_API_KEY", "retired-google"),
            ("ANTHROPIC_API_KEY", "retired-anthropic"),
        ]);
        let credentials = ProviderCredentials::from_lookup(|name| {
            values.get(name).map(|value| (*value).to_owned())
        });

        assert_eq!(
            credentials.openai.as_ref().map(ExposeSecret::expose_secret),
            Some("openai")
        );
        assert!(credentials.openrouter.is_none());
    }

    #[test]
    fn retired_direct_google_and_anthropic_specs_are_rejected() {
        for spec in [
            "google:gemini-3-pro",
            "google-gla:gemini-3-pro",
            "gemini-3-pro",
            "anthropic:claude-opus-5-6",
            "claude-sonnet-5-6",
        ] {
            assert!(
                matches!(
                    ModelSpec::parse(spec),
                    Err(ModelSpecError::RetiredProvider(_))
                ),
                "expected RetiredProvider for {spec}"
            );
        }
        assert_eq!(
            ModelSpec::parse("openrouter:anthropic/claude-sonnet-5.6").unwrap(),
            ModelSpec {
                provider: ModelProvider::OpenRouter,
                model: "anthropic/claude-sonnet-5.6".to_owned(),
            }
        );
    }
}

impl Debug for ProviderCredentials {
    fn fmt(&self, formatter: &mut Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("ProviderCredentials")
            .field("openai", &self.openai.as_ref().map(|_| "[REDACTED]"))
            .field(
                "openrouter",
                &self.openrouter.as_ref().map(|_| "[REDACTED]"),
            )
            .finish()
    }
}

#[derive(Debug, Error)]
pub enum ModelSpecError {
    #[error("model specification is empty")]
    Empty,
    #[error("model specification requires an explicit provider prefix: {0}")]
    MissingProvider(String),
    #[error("model provider {0} has been retired; use openai or openrouter")]
    RetiredProvider(String),
    #[error("unknown model provider {0}")]
    UnknownProvider(String),
    #[error("model name is missing")]
    MissingModel,
}
