//! A new representative, the scheduler and foreground demand share one live task per story.
use crate::{EnqueueRequest, TaskType};
use serde_json::Map;

impl EnqueueRequest {
    pub fn prepare_news_lens(news_item_id: i64) -> Self {
        let mut request = Self::new(TaskType::PrepareNewsLens);
        request.priority = -10;
        request.payload = Some(Map::from_iter([(
            "news_item_id".into(),
            news_item_id.into(),
        )]));
        request.dedupe = Some(true);
        request.dedupe_key = Some(format!("news-lens:{news_item_id}"));
        request
    }

    /// When the input is known, the worker can validate it before the first paid attempt.
    pub fn prepare_news_lens_for_input(
        news_item_id: i64,
        model: &str,
        input_hash: &str,
        encoder_version: i32,
    ) -> Self {
        let mut request = Self::prepare_news_lens(news_item_id);
        let payload = request.payload.get_or_insert_default();
        payload.insert("embedding_model".into(), model.into());
        payload.insert("input_hash".into(), input_hash.into());
        payload.insert("encoder_version".into(), encoder_version.into());
        request
    }
}
