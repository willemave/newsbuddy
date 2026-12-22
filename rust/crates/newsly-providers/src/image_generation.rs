use std::fmt::{self, Debug, Formatter};
use std::future::Future;
use std::pin::Pin;
use std::sync::Arc;
use std::time::Duration;

use base64::Engine;
use reqwest::{StatusCode, Url};
use secrecy::{ExposeSecret, SecretString};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use thiserror::Error;
use uuid::Uuid;

use crate::public_http::{PublicHttpError, retryable_http_error, send_public};
use crate::{BoundedBodyError, read_bounded_response_bytes};

const DEFAULT_OPENROUTER_BASE_URL: &str = "https://openrouter.ai/api/v1";
pub const DEFAULT_INFOGRAPHIC_IMAGE_MODEL: &str = "meta/muse-image-2";
pub const DEFAULT_SITE_FAVICON_MODEL: &str = "recraft/recraft-v4.1-flash-v2";
const OPENROUTER_REFERER: &str = "https://news.willemsavenue.com";
const OPENROUTER_TITLE: &str = "Newsly";
const OPENROUTER_INLINE_ATTEMPTS: usize = 2;
const OPENROUTER_IMAGE_MAX_REDIRECTS: usize = 3;
const DEFAULT_MAX_IMAGE_BYTES: usize = 30_000_000;
const MAX_PROVIDER_ERROR_CHARS: usize = 1_000;
const RETIRED_ENV_VARS: [&str; 5] = [
    "INFOGRAPHIC_GENERATION_PROVIDER",
    "INFOGRAPHIC_GENERATION_MODEL",
    "INFOGRAPHIC_GENERATION_FALLBACK_MODEL",
    "RUNWARE_API_KEY",
    "RUNWARE_API_URL",
];

#[derive(Clone)]
struct ImageGenerationGatewayConfig {
    openrouter_images_endpoint: Url,
    openrouter_api_key: SecretString,
    infographic_models: Vec<String>,
    site_favicon_model: String,
    request_timeout: Duration,
    max_image_bytes: usize,
}

impl Debug for ImageGenerationGatewayConfig {
    fn fmt(&self, formatter: &mut Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("ImageGenerationGatewayConfig")
            .field(
                "openrouter_images_endpoint",
                &self.openrouter_images_endpoint,
            )
            .field("openrouter_api_key", &"[REDACTED]")
            .field("infographic_models", &self.infographic_models)
            .field("site_favicon_model", &self.site_favicon_model)
            .field("request_timeout", &self.request_timeout)
            .field("max_image_bytes", &self.max_image_bytes)
            .finish()
    }
}

impl ImageGenerationGatewayConfig {
    fn from_env() -> Result<Self, ImageGenerationError> {
        Self::from_lookup(|name| std::env::var(name).ok())
    }

    fn from_lookup(lookup: impl Fn(&str) -> Option<String>) -> Result<Self, ImageGenerationError> {
        let lookup_clean = |name: &str| {
            lookup(name)
                .map(|value| value.trim().to_owned())
                .filter(|value| !value.is_empty())
        };
        let present_retired: Vec<&str> = RETIRED_ENV_VARS
            .into_iter()
            .filter(|name| lookup_clean(name).is_some())
            .collect();
        if !present_retired.is_empty() {
            tracing::warn!(
                retired_env_vars = ?present_retired,
                "ignoring retired Runware/legacy image-generation environment variables; OpenRouter owns all image generation"
            );
        }
        let base_url = lookup_clean("OPENROUTER_BASE_URL")
            .unwrap_or_else(|| DEFAULT_OPENROUTER_BASE_URL.to_owned());
        let openrouter_images_endpoint = openrouter_images_endpoint(&base_url)?;
        let openrouter_api_key = lookup_clean("OPENROUTER_API_KEY")
            .map(SecretString::from)
            .ok_or_else(|| {
                ImageGenerationError::InvalidConfiguration(
                    "OPENROUTER_API_KEY is required for image generation".to_owned(),
                )
            })?;
        let infographic_models = resolve_models(
            lookup_clean("OPENROUTER_IMAGE_MODEL")
                .unwrap_or_else(|| DEFAULT_INFOGRAPHIC_IMAGE_MODEL.to_owned()),
            lookup_clean("OPENROUTER_IMAGE_FALLBACK_MODEL"),
        )?;
        let site_favicon_model = normalize_openrouter_model(
            &lookup_clean("SITE_FAVICON_IMAGE_MODEL")
                .unwrap_or_else(|| DEFAULT_SITE_FAVICON_MODEL.to_owned()),
        )
        .ok_or(ImageGenerationError::NoConfiguredModels)?;
        let request_timeout = Duration::from_secs(parse_u64_env(
            "IMAGE_GENERATION_TIMEOUT_SECONDS",
            lookup_clean("IMAGE_GENERATION_TIMEOUT_SECONDS"),
            180,
        )?);
        let max_image_bytes = parse_usize_env(
            "IMAGE_GENERATION_MAX_IMAGE_BYTES",
            lookup_clean("IMAGE_GENERATION_MAX_IMAGE_BYTES"),
            DEFAULT_MAX_IMAGE_BYTES,
        )?;
        let config = Self {
            openrouter_images_endpoint,
            openrouter_api_key,
            infographic_models,
            site_favicon_model,
            request_timeout,
            max_image_bytes,
        };
        config.validate()?;
        Ok(config)
    }

    fn validate(&self) -> Result<(), ImageGenerationError> {
        if self.request_timeout.is_zero() || self.request_timeout > Duration::from_secs(300) {
            return Err(ImageGenerationError::InvalidConfiguration(
                "image generation timeout must be between 1 and 300 seconds".to_owned(),
            ));
        }
        if !(1_024..=100_000_000).contains(&self.max_image_bytes) {
            return Err(ImageGenerationError::InvalidConfiguration(
                "image generation byte bound must be between 1024 and 100000000".to_owned(),
            ));
        }
        if self.infographic_models.is_empty() || self.site_favicon_model.trim().is_empty() {
            return Err(ImageGenerationError::NoConfiguredModels);
        }
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct ImageGenerationUsage {
    pub provider: String,
    pub model: String,
    pub request_id: Option<String>,
    pub input_tokens: Option<i64>,
    pub cache_read_tokens: Option<i64>,
    pub output_tokens: Option<i64>,
    pub total_tokens: Option<i64>,
    pub request_count: i64,
    pub response_cost_usd: Option<f64>,
    pub metadata: Value,
}

pub trait ImageGenerationUsageObserver: Send + Sync {
    fn observe(
        &self,
        usage: ImageGenerationUsage,
    ) -> Pin<Box<dyn Future<Output = Result<(), String>> + Send + '_>>;
}

#[derive(Debug, Clone, PartialEq)]
pub struct GeneratedImage {
    pub bytes: Vec<u8>,
}

#[derive(Debug, Clone)]
pub struct ImageGenerationGateway {
    client: reqwest::Client,
    config: ImageGenerationGatewayConfig,
}

impl ImageGenerationGateway {
    /// Builds an `OpenRouter` image-generation gateway from process configuration.
    ///
    /// # Errors
    ///
    /// Returns an error when the image-provider configuration or HTTP client is invalid.
    pub fn from_env() -> Result<Self, ImageGenerationError> {
        Self::from_config(ImageGenerationGatewayConfig::from_env()?)
    }

    fn from_config(config: ImageGenerationGatewayConfig) -> Result<Self, ImageGenerationError> {
        config.validate()?;
        let client = reqwest::Client::builder()
            .connect_timeout(Duration::from_secs(15))
            .timeout(config.request_timeout)
            .redirect(reqwest::redirect::Policy::none())
            .build()?;
        Ok(Self { client, config })
    }

    pub const fn max_image_bytes(&self) -> usize {
        self.config.max_image_bytes
    }

    /// Generates one 16:9 article or podcast infographic via `OpenRouter`
    /// (`meta/muse-image-2` by default, with optional `OPENROUTER_IMAGE_FALLBACK_MODEL`).
    ///
    /// # Errors
    ///
    /// Returns an error for an invalid prompt, provider failure, malformed response, unsafe image
    /// URL, or response that exceeds the configured byte bound.
    pub async fn generate_infographic(
        &self,
        prompt: &str,
        content_id: i64,
        task_id: i64,
        usage_observer: Arc<dyn ImageGenerationUsageObserver>,
    ) -> Result<GeneratedImage, ImageGenerationError> {
        let models: Vec<&str> = self
            .config
            .infographic_models
            .iter()
            .map(String::as_str)
            .collect();
        self.generate_with_models(
            &models,
            ImageJobContext {
                prompt,
                aspect_ratio: "16:9",
                image_type: "infographic",
                content_id: Some(content_id),
                favicon_host: None,
                task_id,
            },
            usage_observer,
        )
        .await
    }

    /// Generates one 1:1 square site emblem via `OpenRouter` (`recraft/recraft-v4.1-flash-v2` by
    /// default, or configured `SITE_FAVICON_IMAGE_MODEL`). Never falls back to infographic models.
    ///
    /// # Errors
    ///
    /// Returns an error when the prompt is empty, `OpenRouter` rejects or fails the request, or
    /// the returned image violates bounds.
    pub async fn generate_site_emblem(
        &self,
        prompt: &str,
        host: &str,
        task_id: i64,
        usage_observer: Arc<dyn ImageGenerationUsageObserver>,
    ) -> Result<GeneratedImage, ImageGenerationError> {
        self.generate_with_models(
            &[self.config.site_favicon_model.as_str()],
            ImageJobContext {
                prompt,
                aspect_ratio: "1:1",
                image_type: "site_favicon",
                content_id: None,
                favicon_host: Some(host),
                task_id,
            },
            usage_observer,
        )
        .await
    }

    async fn generate_with_models(
        &self,
        models: &[&str],
        context: ImageJobContext<'_>,
        usage_observer: Arc<dyn ImageGenerationUsageObserver>,
    ) -> Result<GeneratedImage, ImageGenerationError> {
        if context.prompt.trim().is_empty() {
            return Err(ImageGenerationError::InvalidPrompt);
        }
        let mut last_error = None;
        for &model in models {
            for inline_attempt in 1..=OPENROUTER_INLINE_ATTEMPTS {
                match self
                    .openrouter_attempt(
                        ImageRequestSpec {
                            model,
                            prompt: context.prompt,
                            aspect_ratio: context.aspect_ratio,
                            inline_attempt,
                            image_type: context.image_type,
                            favicon_host: context.favicon_host,
                        },
                        Arc::clone(&usage_observer),
                    )
                    .await
                {
                    Ok(image) => return Ok(image),
                    Err(error) => {
                        let retry_inline = error.inline_retry_allowed()
                            && inline_attempt < OPENROUTER_INLINE_ATTEMPTS;
                        let allow_fallback = error.fallback_model_allowed();
                        tracing::warn!(
                            image_type = context.image_type,
                            content_id = context.content_id,
                            host = context.favicon_host,
                            task_id = context.task_id,
                            model,
                            inline_attempt,
                            retryable = error.retryable(),
                            inline_retry = retry_inline,
                            error = %error,
                            "OpenRouter image attempt failed"
                        );
                        last_error = Some(error);
                        if !retry_inline {
                            if !allow_fallback {
                                return Err(
                                    last_error.unwrap_or(ImageGenerationError::NoConfiguredModels)
                                );
                            }
                            break;
                        }
                    }
                }
            }
        }
        Err(last_error.unwrap_or(ImageGenerationError::NoConfiguredModels))
    }

    async fn openrouter_attempt(
        &self,
        spec: ImageRequestSpec<'_>,
        usage_observer: Arc<dyn ImageGenerationUsageObserver>,
    ) -> Result<GeneratedImage, ImageGenerationError> {
        let local_request_id = Uuid::new_v4().to_string();
        let request = OpenRouterImageRequest {
            model: spec.model,
            prompt: spec.prompt,
            aspect_ratio: spec.aspect_ratio,
            response_format: "b64_json",
            provider: json!({ "data_collection": "deny" }),
        };
        let response = self
            .client
            .post(self.config.openrouter_images_endpoint.clone())
            .bearer_auth(self.config.openrouter_api_key.expose_secret())
            .header("HTTP-Referer", OPENROUTER_REFERER)
            .header("X-Title", OPENROUTER_TITLE)
            .json(&request)
            .send()
            .await
            .map_err(ImageGenerationError::OpenRouterRequest)?;
        let status = response.status();
        let header_generation_id = response_header(response.headers(), "x-generation-id")
            .or_else(|| response_header(response.headers(), "x-request-id"));
        let upstream_provider = response_header(response.headers(), "x-provider-name");
        let response_bound = self
            .config
            .max_image_bytes
            .saturating_mul(4)
            .saturating_div(3)
            .saturating_add(2_000_000);
        let body = read_bounded_response_bytes(response, response_bound)
            .await
            .map_err(|error| map_bounded_body_error(error, response_bound))?;
        if !status.is_success() {
            return Err(parse_openrouter_error(status, &body));
        }
        let payload: OpenRouterImageResponse = serde_json::from_slice(&body).map_err(|error| {
            ImageGenerationError::OpenRouterPayload(format!(
                "OpenRouter returned invalid JSON: {error}"
            ))
        })?;
        let item = payload.data.into_iter().next();
        // Record observed billable usage before validating/decoding the payload (P27).
        if payload.usage.is_some() || item.is_some() {
            let usage_payload = payload.usage.unwrap_or_default();
            let usage_record = build_image_usage(
                &spec,
                payload.id,
                header_generation_id,
                upstream_provider.as_deref(),
                local_request_id,
                item.as_ref().and_then(|entry| entry.media_type.as_deref()),
                &usage_payload,
            );
            observe_image_usage(usage_observer, usage_record).await?;
        }
        if let Some(error) = payload.error {
            return Err(embedded_openrouter_error(error));
        }
        let item = item.ok_or_else(|| {
            ImageGenerationError::OpenRouterPayload(
                "OpenRouter did not return image data".to_owned(),
            )
        })?;

        let bytes = self.extract_image_bytes(item).await?;
        if bytes.is_empty() {
            return Err(ImageGenerationError::EmptyImage);
        }
        if bytes.len() > self.config.max_image_bytes {
            return Err(ImageGenerationError::ResponseTooLarge {
                limit: self.config.max_image_bytes,
            });
        }
        Ok(GeneratedImage { bytes })
    }

    async fn extract_image_bytes(
        &self,
        item: OpenRouterImageData,
    ) -> Result<Vec<u8>, ImageGenerationError> {
        if let Some(encoded) = item.b64_json.filter(|value| !value.trim().is_empty()) {
            return decode_base64_image(&encoded);
        }
        if let Some(url) = item.url.filter(|value| !value.trim().is_empty()) {
            if url.starts_with("data:") {
                return decode_base64_image(&url);
            }
            return self.download_public_image(&url).await;
        }
        Err(ImageGenerationError::OpenRouterPayload(
            "OpenRouter image item contained neither b64_json nor url".to_owned(),
        ))
    }

    async fn download_public_image(&self, raw_url: &str) -> Result<Vec<u8>, ImageGenerationError> {
        let max_bytes = self.config.max_image_bytes;
        let timeout = self.config.request_timeout;
        tokio::time::timeout(timeout, async {
            let response = send_public(
                raw_url,
                timeout,
                Duration::from_secs(15),
                "Newsly/1.0 Image Generation",
                Some("image/*,application/octet-stream"),
                OPENROUTER_IMAGE_MAX_REDIRECTS,
                true,
            )
            .await
            .map_err(|error| map_public_http_error(error, max_bytes))?
            .response;
            let status = response.status();
            if !status.is_success() {
                return Err(ImageGenerationError::OpenRouterImageStatus(status));
            }
            read_bounded_response_bytes(response, max_bytes)
                .await
                .map_err(|error| map_download_body_error(error, max_bytes))
        })
        .await
        .map_err(|_| ImageGenerationError::OpenRouterDownloadTimeout)?
    }
}

fn response_header(headers: &reqwest::header::HeaderMap, name: &str) -> Option<String> {
    headers
        .get(name)
        .and_then(|value| value.to_str().ok())
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_owned)
}

fn decode_base64_image(raw: &str) -> Result<Vec<u8>, ImageGenerationError> {
    let trimmed = raw.trim();
    let payload = if let Some(rest) = trimmed.strip_prefix("data:") {
        let (_, encoded) = rest.split_once(";base64,").ok_or_else(|| {
            ImageGenerationError::OpenRouterPayload(
                "OpenRouter data URL was not base64-encoded".to_owned(),
            )
        })?;
        encoded
    } else {
        trimmed
    };
    Ok(base64::engine::general_purpose::STANDARD.decode(payload)?)
}

fn openrouter_images_endpoint(base_url: &str) -> Result<Url, ImageGenerationError> {
    let mut base = Url::parse(base_url)
        .map_err(|error| ImageGenerationError::InvalidConfiguration(error.to_string()))?;
    if !matches!(base.scheme(), "http" | "https") {
        return Err(ImageGenerationError::InvalidConfiguration(
            "OPENROUTER_BASE_URL must use http or https".to_owned(),
        ));
    }
    if !base.path().ends_with('/') {
        base.set_path(&format!("{}/", base.path().trim_end_matches('/')));
    }
    base.join("images/generations")
        .map_err(|error| ImageGenerationError::InvalidConfiguration(error.to_string()))
}

fn build_image_usage(
    spec: &ImageRequestSpec<'_>,
    payload_id: Option<String>,
    header_generation_id: Option<String>,
    upstream_provider: Option<&str>,
    local_request_id: String,
    media_type: Option<&str>,
    usage: &OpenRouterImageUsage,
) -> ImageGenerationUsage {
    let response_cost_usd = value_as_f64(usage.cost.as_ref());
    let request_id = payload_id
        .filter(|value| !value.trim().is_empty())
        .or(header_generation_id)
        .or(Some(local_request_id));
    let metadata = json!({
        "image_type": spec.image_type,
        "host": spec.favicon_host,
        "provider": "openrouter",
        "upstream_provider": upstream_provider,
        "aspect_ratio": spec.aspect_ratio,
        "media_type": media_type,
        "billable_image_count": 1,
        "response_cost_usd": usage.cost,
        "image_tokens": usage.completion_tokens_details.as_ref().and_then(|d| d.image_tokens),
        "reasoning_tokens": usage.completion_tokens_details.as_ref().and_then(|d| d.reasoning_tokens),
        "inline_attempt": spec.inline_attempt,
    });
    ImageGenerationUsage {
        provider: "openrouter".to_owned(),
        model: spec.model.to_owned(),
        request_id,
        input_tokens: usage.prompt_tokens,
        cache_read_tokens: usage
            .prompt_tokens_details
            .as_ref()
            .and_then(|details| details.cached_tokens),
        output_tokens: usage.completion_tokens,
        total_tokens: usage.total_tokens,
        request_count: 1,
        response_cost_usd,
        metadata,
    }
}

async fn observe_image_usage(
    observer: Arc<dyn ImageGenerationUsageObserver>,
    usage: ImageGenerationUsage,
) -> Result<(), ImageGenerationError> {
    observer
        .observe(usage)
        .await
        .map_err(ImageGenerationError::UsageObservation)
}

struct ImageJobContext<'a> {
    prompt: &'a str,
    aspect_ratio: &'static str,
    image_type: &'static str,
    content_id: Option<i64>,
    favicon_host: Option<&'a str>,
    task_id: i64,
}

struct ImageRequestSpec<'a> {
    model: &'a str,
    prompt: &'a str,
    aspect_ratio: &'static str,
    inline_attempt: usize,
    image_type: &'static str,
    favicon_host: Option<&'a str>,
}

#[derive(Debug, Serialize)]
struct OpenRouterImageRequest<'a> {
    model: &'a str,
    prompt: &'a str,
    aspect_ratio: &'static str,
    response_format: &'static str,
    provider: Value,
}

#[derive(Debug, Deserialize)]
struct OpenRouterImageResponse {
    #[serde(default)]
    id: Option<String>,
    #[serde(default)]
    data: Vec<OpenRouterImageData>,
    #[serde(default)]
    usage: Option<OpenRouterImageUsage>,
    #[serde(default)]
    error: Option<OpenRouterErrorDetail>,
}

#[derive(Debug, Deserialize)]
struct OpenRouterImageData {
    #[serde(default)]
    b64_json: Option<String>,
    #[serde(default)]
    url: Option<String>,
    #[serde(default)]
    media_type: Option<String>,
}

#[derive(Debug, Default, Deserialize)]
struct OpenRouterImageUsage {
    #[serde(default)]
    prompt_tokens: Option<i64>,
    #[serde(default)]
    completion_tokens: Option<i64>,
    #[serde(default)]
    total_tokens: Option<i64>,
    #[serde(default)]
    cost: Option<Value>,
    #[serde(default)]
    prompt_tokens_details: Option<OpenRouterPromptTokensDetails>,
    #[serde(default)]
    completion_tokens_details: Option<OpenRouterCompletionTokensDetails>,
}

#[derive(Debug, Default, Deserialize)]
struct OpenRouterPromptTokensDetails {
    #[serde(default)]
    cached_tokens: Option<i64>,
}

#[derive(Debug, Default, Deserialize)]
struct OpenRouterCompletionTokensDetails {
    #[serde(default)]
    reasoning_tokens: Option<i64>,
    #[serde(default)]
    image_tokens: Option<i64>,
}

#[derive(Debug, Deserialize)]
struct OpenRouterErrorEnvelope {
    error: Option<OpenRouterErrorDetail>,
}

#[derive(Debug, Deserialize)]
struct OpenRouterErrorDetail {
    message: Option<String>,
    code: Option<Value>,
}

fn parse_openrouter_error(status: StatusCode, body: &[u8]) -> ImageGenerationError {
    if let Ok(envelope) = serde_json::from_slice::<OpenRouterErrorEnvelope>(body)
        && let Some(detail) = envelope.error
    {
        return format_openrouter_error(status, detail);
    }
    ImageGenerationError::OpenRouterStatus {
        status,
        message: bounded_text(body, MAX_PROVIDER_ERROR_CHARS),
    }
}

fn embedded_openrouter_error(detail: OpenRouterErrorDetail) -> ImageGenerationError {
    let status = detail
        .code
        .as_ref()
        .and_then(|value| {
            value
                .as_u64()
                .or_else(|| value.as_str().and_then(|text| text.parse::<u64>().ok()))
        })
        .and_then(|code| u16::try_from(code).ok())
        .and_then(|code| StatusCode::from_u16(code).ok())
        .filter(|code| code.is_client_error() || code.is_server_error())
        .unwrap_or(StatusCode::BAD_GATEWAY);
    format_openrouter_error(status, detail)
}

fn format_openrouter_error(
    status: StatusCode,
    detail: OpenRouterErrorDetail,
) -> ImageGenerationError {
    let base_message = detail
        .message
        .unwrap_or_else(|| "OpenRouter image request failed".to_owned());
    let formatted = match detail.code {
        Some(Value::String(code)) if !code.trim().is_empty() => format!("{base_message} ({code})"),
        _ => base_message,
    };
    ImageGenerationError::OpenRouterStatus {
        status,
        message: formatted.chars().take(MAX_PROVIDER_ERROR_CHARS).collect(),
    }
}

fn map_bounded_body_error(error: BoundedBodyError, limit: usize) -> ImageGenerationError {
    match error {
        BoundedBodyError::Transport(source) => ImageGenerationError::Http(source),
        BoundedBodyError::TooLarge(_) => ImageGenerationError::ResponseTooLarge { limit },
    }
}

fn map_download_body_error(error: BoundedBodyError, limit: usize) -> ImageGenerationError {
    match error {
        BoundedBodyError::Transport(source) => ImageGenerationError::OpenRouterDownload(source),
        BoundedBodyError::TooLarge(_) => ImageGenerationError::ResponseTooLarge { limit },
    }
}

fn map_public_http_error(error: PublicHttpError, limit: usize) -> ImageGenerationError {
    match error {
        PublicHttpError::Http(error) => ImageGenerationError::OpenRouterDownload(error),
        PublicHttpError::Status { status, .. } => {
            ImageGenerationError::OpenRouterImageStatus(status)
        }
        PublicHttpError::Deadline => ImageGenerationError::OpenRouterDownloadTimeout,
        PublicHttpError::TooLarge => ImageGenerationError::ResponseTooLarge { limit },
        PublicHttpError::Url(_) | PublicHttpError::Redirect => {
            ImageGenerationError::UnsafeProviderImageUrl
        }
    }
}

fn normalize_openrouter_model(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    let stripped = trimmed
        .strip_prefix("openrouter:")
        .unwrap_or(trimmed)
        .trim();
    (!stripped.is_empty()).then(|| stripped.to_owned())
}

fn resolve_models(
    primary: String,
    fallback: Option<String>,
) -> Result<Vec<String>, ImageGenerationError> {
    let mut models = Vec::new();
    for model in [Some(primary), fallback].into_iter().flatten() {
        if let Some(normalized) = normalize_openrouter_model(&model)
            && !models.iter().any(|existing| existing == &normalized)
        {
            models.push(normalized);
        }
    }
    if models.is_empty() {
        return Err(ImageGenerationError::NoConfiguredModels);
    }
    Ok(models)
}

fn parse_u64_env(
    name: &str,
    value: Option<String>,
    default: u64,
) -> Result<u64, ImageGenerationError> {
    value.map_or(Ok(default), |value| {
        value.parse::<u64>().map_err(|_| {
            ImageGenerationError::InvalidConfiguration(format!(
                "{name} must be an unsigned integer"
            ))
        })
    })
}

fn parse_usize_env(
    name: &str,
    value: Option<String>,
    default: usize,
) -> Result<usize, ImageGenerationError> {
    value.map_or(Ok(default), |value| {
        value.parse::<usize>().map_err(|_| {
            ImageGenerationError::InvalidConfiguration(format!(
                "{name} must be an unsigned integer"
            ))
        })
    })
}

fn value_as_f64(value: Option<&Value>) -> Option<f64> {
    match value {
        Some(Value::Number(number)) => number.as_f64(),
        Some(Value::String(value)) => value.parse().ok(),
        _ => None,
    }
}

fn bounded_text(bytes: &[u8], max_chars: usize) -> String {
    String::from_utf8_lossy(bytes)
        .chars()
        .take(max_chars)
        .collect()
}

#[derive(Debug, Error)]
pub enum ImageGenerationError {
    #[error("invalid image-generation configuration: {0}")]
    InvalidConfiguration(String),
    #[error("image-generation prompt is empty")]
    InvalidPrompt,
    #[error("no image-generation models are configured")]
    NoConfiguredModels,
    #[error("OpenRouter image request failed")]
    OpenRouterRequest(#[source] reqwest::Error),
    #[error("OpenRouter image download failed")]
    OpenRouterDownload(#[source] reqwest::Error),
    #[error("OpenRouter image download exceeded its deadline")]
    OpenRouterDownloadTimeout,
    #[error("OpenRouter returned HTTP {status}: {message}")]
    OpenRouterStatus { status: StatusCode, message: String },
    #[error("OpenRouter returned an invalid image payload: {0}")]
    OpenRouterPayload(String),
    #[error("OpenRouter image download returned HTTP {0}")]
    OpenRouterImageStatus(StatusCode),
    #[error("provider image URL must be a valid HTTPS URL")]
    UnsafeProviderImageUrl,
    #[error("image provider returned an empty image")]
    EmptyImage,
    #[error("image provider response exceeded the {limit}-byte bound")]
    ResponseTooLarge { limit: usize },
    #[error("image provider returned invalid base64")]
    Base64(#[from] base64::DecodeError),
    #[error("image usage observation failed: {0}")]
    UsageObservation(String),
    #[error("image provider HTTP client failed")]
    Http(#[from] reqwest::Error),
}

impl ImageGenerationError {
    pub fn retryable(&self) -> bool {
        match self {
            Self::OpenRouterRequest(error)
            | Self::OpenRouterDownload(error)
            | Self::Http(error) => retryable_http_error(error),
            Self::OpenRouterStatus { status, .. } | Self::OpenRouterImageStatus(status) => {
                status.is_server_error()
                    || matches!(
                        *status,
                        StatusCode::REQUEST_TIMEOUT | StatusCode::TOO_MANY_REQUESTS
                    )
            }
            Self::OpenRouterDownloadTimeout | Self::UsageObservation(_) => true,
            Self::ResponseTooLarge { .. }
            | Self::InvalidConfiguration(_)
            | Self::InvalidPrompt
            | Self::NoConfiguredModels
            | Self::UnsafeProviderImageUrl
            | Self::EmptyImage
            | Self::Base64(_)
            | Self::OpenRouterPayload(_) => false,
        }
    }

    /// Only pre-billing request failures may trigger an immediate inline retry of the generation
    /// call. Post-200 failures (usage persistence or image URL download) must never buy a
    /// duplicate image in the same attempt (P10/P27).
    fn inline_retry_allowed(&self) -> bool {
        match self {
            Self::OpenRouterRequest(error) | Self::Http(error) => retryable_http_error(error),
            Self::OpenRouterStatus { status, .. } => {
                status.is_server_error()
                    || matches!(
                        *status,
                        StatusCode::REQUEST_TIMEOUT | StatusCode::TOO_MANY_REQUESTS
                    )
            }
            _ => false,
        }
    }

    fn fallback_model_allowed(&self) -> bool {
        match self {
            Self::OpenRouterStatus { status, .. } => {
                self.inline_retry_allowed() || *status == StatusCode::NOT_FOUND
            }
            _ => self.inline_retry_allowed(),
        }
    }
}

#[cfg(test)]
mod tests;
