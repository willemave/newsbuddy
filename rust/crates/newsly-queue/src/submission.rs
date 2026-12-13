//! Shared submission deliveries. Child analysis jobs have separate deduplication rules.

use serde_json::{Map, Value};

use crate::{EnqueueRequest, TaskType};

impl EnqueueRequest {
    /// A submitted URL is analyzed once per content item, with access for each submitter.
    pub fn analyze_submission(
        content_id: i64,
        user_id: i64,
        instruction: Option<&str>,
        crawl_links: bool,
    ) -> Self {
        let mut payload = Map::from_iter([("content_id".to_owned(), Value::from(content_id))]);
        if let Some(instruction) = instruction {
            payload.insert("instruction".to_owned(), Value::from(instruction));
        }
        if crawl_links {
            payload.insert("crawl_links".to_owned(), Value::Bool(true));
        }
        let mut request = Self::new(TaskType::AnalyzeUrl);
        request.content_id = Some(content_id);
        request.payload = Some(payload);
        request.dedupe = Some(true);
        request.access_user_id = Some(user_id);
        request
    }

    /// Direct submissions and delayed summary follow-ups must share the same chat identity.
    pub fn dig_deeper(content_id: i64, user_id: i64, initial_message: Option<&str>) -> Self {
        let mut payload = Map::from_iter([("user_id".to_owned(), Value::from(user_id))]);
        if let Some(message) = initial_message {
            payload.insert("initial_message".to_owned(), Value::from(message));
        }
        let digest = newsly_domain::sha256_hex(initial_message.unwrap_or_default().as_bytes());
        let mut request = Self::new(TaskType::DigDeeper);
        request.content_id = Some(content_id);
        request.payload = Some(payload);
        request.owner_user_id = Some(user_id);
        request.dedupe_key = Some(format!(
            "dig_deeper|user:{user_id}|content:{content_id}|message:{}",
            &digest[..16]
        ));
        request
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn explicit_and_default_chat_keys_match_persisted_deliveries() {
        let explicit = EnqueueRequest::dig_deeper(42, 7, Some("Café 📰"));
        assert_eq!(explicit.owner_user_id, Some(7));
        assert_eq!(explicit.content_id, Some(42));
        assert_eq!(
            explicit.dedupe_key.as_deref(),
            Some("dig_deeper|user:7|content:42|message:208347cc1448e442")
        );
        assert_eq!(
            Value::Object(explicit.payload.unwrap()),
            json!({"user_id":7, "initial_message":"Café 📰"})
        );

        let default = EnqueueRequest::dig_deeper(42, 7, None);
        assert_eq!(
            default.dedupe_key.as_deref(),
            Some("dig_deeper|user:7|content:42|message:e3b0c44298fc1c14")
        );
        assert_eq!(
            Value::Object(default.payload.unwrap()),
            json!({"user_id":7})
        );
    }

    #[test]
    fn shared_analysis_grants_access_and_only_forwards_requested_options() {
        let simple = EnqueueRequest::analyze_submission(42, 7, None, false);
        assert_eq!(simple.access_user_id, Some(7));
        assert_eq!(simple.owner_user_id, None);
        assert_eq!(simple.dedupe, Some(true));
        assert_eq!(
            Value::Object(simple.payload.unwrap()),
            json!({"content_id":42})
        );
        let crawl = EnqueueRequest::analyze_submission(42, 8, Some("Read the paper"), true);
        assert_eq!(
            Value::Object(crawl.payload.unwrap()),
            json!({"content_id":42, "instruction":"Read the paper","crawl_links":true})
        );
    }
}
