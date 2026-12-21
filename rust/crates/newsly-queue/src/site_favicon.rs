//! Per-host favicon resolution tasks share one deduplicated image-queue job per host.

use serde_json::{Map, Value};

use crate::{EnqueueRequest, PayloadError, TaskType};

impl EnqueueRequest {
    /// Enqueues a low-priority deduplicated site favicon resolution task for a normalized host.
    #[must_use]
    pub fn resolve_site_favicon(host: &str, publisher_name: Option<&str>) -> Self {
        let mut request = Self::new(TaskType::ResolveSiteFavicon);
        request.priority = -10;
        let mut payload = Map::from_iter([("host".to_owned(), host.into())]);
        if let Some(name) = publisher_name
            .map(str::trim)
            .filter(|value| !value.is_empty())
        {
            payload.insert("publisher_name".to_owned(), name.into());
        }
        request.payload = Some(payload);
        request.dedupe = Some(true);
        request.dedupe_key = Some(format!("site-favicon:{host}"));
        request
    }
}

pub(crate) fn normalize_resolve_site_favicon_payload(
    payload: &mut Map<String, Value>,
) -> Result<(), PayloadError> {
    let task_type = TaskType::ResolveSiteFavicon;
    match payload.get("host") {
        None | Some(Value::Null) => {
            return Err(PayloadError::MissingField {
                task_type,
                field: "host",
            });
        }
        Some(Value::String(value)) => {
            let trimmed = value.trim();
            if trimmed.is_empty() || trimmed.len() > 253 {
                return Err(PayloadError::OutOfRange {
                    task_type,
                    field: "host",
                });
            }
        }
        Some(_) => {
            return Err(PayloadError::WrongType {
                task_type,
                field: "host",
            });
        }
    }
    match payload.get("publisher_name") {
        Some(Value::Null) => {
            payload.remove("publisher_name");
        }
        None | Some(Value::String(_)) => {}
        Some(_) => {
            return Err(PayloadError::WrongType {
                task_type,
                field: "publisher_name",
            });
        }
    }
    match payload.get("force") {
        None | Some(Value::Null) => {
            payload.insert("force".to_owned(), Value::Bool(false));
        }
        Some(Value::Bool(_)) => {}
        Some(_) => {
            return Err(PayloadError::WrongType {
                task_type,
                field: "force",
            });
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn resolve_site_favicon_payload_normalizes_and_bounds_host() {
        let request = EnqueueRequest::resolve_site_favicon("nytimes.com", Some("NYT"));
        assert_eq!(request.priority, -10);
        assert_eq!(request.dedupe, Some(true));
        assert_eq!(
            request.dedupe_key.as_deref(),
            Some("site-favicon:nytimes.com")
        );

        let normalized = TaskType::ResolveSiteFavicon
            .normalize_payload(request.payload)
            .unwrap();
        assert_eq!(normalized["host"], json!("nytimes.com"));
        assert_eq!(normalized["publisher_name"], json!("NYT"));
        assert_eq!(normalized["force"], json!(false));

        let long_host = "a".repeat(254);
        let invalid = json!({ "host": long_host }).as_object().cloned();
        assert_eq!(
            TaskType::ResolveSiteFavicon.normalize_payload(invalid),
            Err(PayloadError::OutOfRange {
                task_type: TaskType::ResolveSiteFavicon,
                field: "host",
            })
        );
    }
}
