use std::sync::Arc;

use uuid::Uuid;

use super::runware_request::RunwareRequest;
use super::{
    GeneratedImage, ImageGenerationError, ImageGenerationGateway, ImageGenerationUsageObserver,
    RUNWARE_INLINE_ATTEMPTS,
};

impl ImageGenerationGateway {
    /// Generates one 512×512 square site emblem via Runware FLUX.1 [schnell] (or configured
    /// `SITE_FAVICON_IMAGE_MODEL`). Never loops over infographic models and never falls back to
    /// Google/Gemini.
    ///
    /// # Errors
    ///
    /// Returns an error when the prompt is empty, `RUNWARE_API_KEY` is unconfigured, Runware
    /// rejects or fails the request, or the returned image violates bounds.
    pub async fn generate_site_emblem(
        &self,
        prompt: &str,
        host: &str,
        task_id: i64,
        usage_observer: Arc<dyn ImageGenerationUsageObserver>,
    ) -> Result<GeneratedImage, ImageGenerationError> {
        if prompt.trim().is_empty() {
            return Err(ImageGenerationError::InvalidPrompt);
        }
        let api_key = self.config.runware_api_key.as_ref().ok_or_else(|| {
            ImageGenerationError::InvalidConfiguration(
                "RUNWARE_API_KEY is required for site emblem fallback".to_owned(),
            )
        })?;
        let model = self.config.site_favicon_model.as_str();
        let mut last_error = None;
        for inline_attempt in 1..=RUNWARE_INLINE_ATTEMPTS {
            let task_uuid = Uuid::new_v4().to_string();
            let request = RunwareRequest::new_site_emblem(prompt, model, &task_uuid);
            match self
                .runware_attempt(
                    api_key,
                    &request,
                    inline_attempt,
                    "site_favicon",
                    Some(host),
                    Arc::clone(&usage_observer),
                )
                .await
            {
                Ok(image) => return Ok(image),
                Err(error) if error.runware_concurrency_limited() => return Err(error),
                Err(error) => {
                    let retry_inline =
                        error.retryable() && inline_attempt < RUNWARE_INLINE_ATTEMPTS;
                    tracing::warn!(
                        host,
                        task_id,
                        model,
                        inline_attempt,
                        retryable = error.retryable(),
                        error = %error,
                        "Runware site emblem attempt failed"
                    );
                    last_error = Some(error);
                    if !retry_inline {
                        break;
                    }
                }
            }
        }
        Err(last_error.unwrap_or(ImageGenerationError::NoConfiguredModels))
    }
}
