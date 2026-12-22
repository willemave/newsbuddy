use std::fmt::Write as _;
use std::future::Future;
use std::pin::Pin;
use std::sync::{Arc, Mutex};

use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;

use super::*;

#[derive(Debug, Default)]
struct RecordingUsageObserver {
    observations: Mutex<Vec<ImageGenerationUsage>>,
}

impl ImageGenerationUsageObserver for RecordingUsageObserver {
    fn observe(
        &self,
        usage: ImageGenerationUsage,
    ) -> Pin<Box<dyn Future<Output = Result<(), String>> + Send + '_>> {
        Box::pin(async move {
            self.observations.lock().unwrap().push(usage);
            Ok(())
        })
    }
}

struct StubResponse {
    status: u16,
    headers: Vec<(&'static str, &'static str)>,
    body: String,
}

async fn spawn_stub_openrouter(
    responses: Vec<StubResponse>,
) -> (String, tokio::task::JoinHandle<Vec<Value>>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let handle = tokio::spawn(async move {
        let mut recorded_bodies = Vec::new();
        for StubResponse {
            status,
            headers: extra_headers,
            body,
        } in responses
        {
            let (mut socket, _) = listener.accept().await.unwrap();
            let mut buffer = Vec::new();
            let mut chunk = [0_u8; 4096];
            let mut header_end = None;
            let mut content_length = 0_usize;
            loop {
                let n = socket.read(&mut chunk).await.unwrap();
                if n == 0 {
                    break;
                }
                buffer.extend_from_slice(&chunk[..n]);
                if header_end.is_none()
                    && let Some(pos) = buffer.windows(4).position(|window| window == b"\r\n\r\n")
                {
                    header_end = Some(pos + 4);
                    let headers_text = String::from_utf8_lossy(&buffer[..pos]);
                    for line in headers_text.lines() {
                        if let Some((name, value)) = line.split_once(':')
                            && name.eq_ignore_ascii_case("content-length")
                        {
                            content_length = value.trim().parse().unwrap_or(0);
                        }
                    }
                }
                if let Some(end) = header_end
                    && buffer.len() >= end + content_length
                {
                    break;
                }
            }
            if let Some(end) = header_end {
                let body_bytes = &buffer[end..buffer.len().min(end + content_length)];
                if let Ok(parsed) = serde_json::from_slice::<Value>(body_bytes) {
                    recorded_bodies.push(parsed);
                }
            }
            let reason = StatusCode::from_u16(status)
                .ok()
                .and_then(|code| code.canonical_reason())
                .unwrap_or("OK");
            let mut response = format!(
                "HTTP/1.1 {status} {reason}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n",
                body.len()
            );
            for (name, value) in extra_headers {
                let _ = write!(response, "{name}: {value}\r\n");
            }
            response.push_str("\r\n");
            response.push_str(&body);
            socket.write_all(response.as_bytes()).await.unwrap();
            let _ = socket.shutdown().await;
        }
        recorded_bodies
    });
    (format!("http://{addr}/api/v1"), handle)
}

fn test_gateway(base_url: &str, infographic_models: Vec<String>) -> ImageGenerationGateway {
    ImageGenerationGateway::from_config(ImageGenerationGatewayConfig {
        openrouter_images_endpoint: openrouter_images_endpoint(base_url).unwrap(),
        openrouter_api_key: SecretString::from("test-openrouter-key".to_owned()),
        infographic_models,
        site_favicon_model: DEFAULT_SITE_FAVICON_MODEL.to_owned(),
        request_timeout: Duration::from_secs(10),
        max_image_bytes: 1_000_000,
    })
    .unwrap()
}

#[tokio::test]
async fn infographic_posts_muse_16_9_and_records_provider_reported_usage() {
    let encoded_png = base64::engine::general_purpose::STANDARD.encode(b"fake-webp-bytes");
    let response_body = json!({
        "created": 1_797_914_298_i64,
        "data": [{
            "b64_json": encoded_png,
            "media_type": "image/webp"
        }],
        "usage": {
            "prompt_tokens": 27,
            "completion_tokens": 10_768,
            "total_tokens": 10_795,
            "cost": 0.01,
            "prompt_tokens_details": {"cached_tokens": 0},
            "completion_tokens_details": {"reasoning_tokens": 0, "image_tokens": 10_768}
        }
    })
    .to_string();
    let (base_url, server) = spawn_stub_openrouter(vec![StubResponse {
        status: 200,
        headers: vec![
            ("x-generation-id", "gen-img-muse-1"),
            ("x-provider-name", "Meta"),
        ],
        body: response_body,
    }])
    .await;

    let gateway = test_gateway(&base_url, vec![DEFAULT_INFOGRAPHIC_IMAGE_MODEL.to_owned()]);
    let observer = Arc::new(RecordingUsageObserver::default());
    let image = gateway
        .generate_infographic(
            "Editorial transit map on warm paper",
            42,
            99,
            Arc::clone(&observer) as Arc<dyn ImageGenerationUsageObserver>,
        )
        .await
        .expect("Muse 2 infographic should succeed");

    assert_eq!(image.bytes, b"fake-webp-bytes");
    let requests = server.await.unwrap();
    assert_eq!(requests.len(), 1);
    assert_eq!(requests[0]["model"], DEFAULT_INFOGRAPHIC_IMAGE_MODEL);
    assert_eq!(requests[0]["aspect_ratio"], "16:9");
    assert_eq!(requests[0]["response_format"], "b64_json");
    assert_eq!(requests[0]["provider"], json!({"data_collection": "deny"}));

    let observations = observer.observations.lock().unwrap();
    assert_eq!(observations.len(), 1);
    assert_eq!(observations[0].provider, "openrouter");
    assert_eq!(observations[0].model, DEFAULT_INFOGRAPHIC_IMAGE_MODEL);
    assert_eq!(
        observations[0].request_id.as_deref(),
        Some("gen-img-muse-1")
    );
    assert_eq!(observations[0].input_tokens, Some(27));
    assert_eq!(observations[0].cache_read_tokens, Some(0));
    assert_eq!(observations[0].output_tokens, Some(10_768));
    assert_eq!(observations[0].total_tokens, Some(10_795));
    assert_eq!(observations[0].response_cost_usd, Some(0.01));
    assert_eq!(observations[0].metadata["upstream_provider"], "Meta");
    assert_eq!(observations[0].metadata["aspect_ratio"], "16:9");
}

#[tokio::test]
async fn site_emblem_posts_recraft_1_1_and_records_usage_before_decode_error() {
    let response_body = json!({
        "created": 1_797_914_302_i64,
        "data": [{
            "b64_json": "%%%not-valid-base64%%%",
            "media_type": "image/webp"
        }],
        "usage": {
            "prompt_tokens": 36,
            "completion_tokens": 4_175,
            "total_tokens": 4_211,
            "cost": 0.007
        }
    })
    .to_string();
    let (base_url, server) = spawn_stub_openrouter(vec![StubResponse {
        status: 200,
        headers: vec![
            ("x-generation-id", "gen-img-recraft-1"),
            ("x-provider-name", "Recraft"),
        ],
        body: response_body,
    }])
    .await;

    let gateway = test_gateway(&base_url, vec![DEFAULT_INFOGRAPHIC_IMAGE_MODEL.to_owned()]);
    let observer = Arc::new(RecordingUsageObserver::default());
    let err = gateway
        .generate_site_emblem(
            "Minimalist geometric mark",
            "example.com",
            7,
            Arc::clone(&observer) as Arc<dyn ImageGenerationUsageObserver>,
        )
        .await
        .expect_err("corrupt base64 should fail after recording billable usage");

    assert!(matches!(err, ImageGenerationError::Base64(_)));
    assert!(!err.retryable());

    let requests = server.await.unwrap();
    assert_eq!(requests.len(), 1);
    assert_eq!(requests[0]["model"], DEFAULT_SITE_FAVICON_MODEL);
    assert_eq!(requests[0]["aspect_ratio"], "1:1");
    assert_eq!(requests[0]["response_format"], "b64_json");

    let observations = observer.observations.lock().unwrap();
    assert_eq!(observations.len(), 1);
    assert_eq!(observations[0].provider, "openrouter");
    assert_eq!(observations[0].model, DEFAULT_SITE_FAVICON_MODEL);
    assert_eq!(
        observations[0].request_id.as_deref(),
        Some("gen-img-recraft-1")
    );
    assert_eq!(observations[0].response_cost_usd, Some(0.007));
    assert_eq!(observations[0].metadata["image_type"], "site_favicon");
    assert_eq!(observations[0].metadata["host"], "example.com");
}

#[tokio::test]
async fn non_retryable_auth_error_stops_immediately_without_retrying_or_fallback() {
    let error_body = json!({
        "error": {
            "message": "Invalid API key",
            "code": 401
        }
    })
    .to_string();
    let (base_url, server) = spawn_stub_openrouter(vec![StubResponse {
        status: 401,
        headers: vec![],
        body: error_body,
    }])
    .await;

    let gateway = test_gateway(
        &base_url,
        vec![
            DEFAULT_INFOGRAPHIC_IMAGE_MODEL.to_owned(),
            "fallback/model".to_owned(),
        ],
    );
    let observer = Arc::new(RecordingUsageObserver::default());
    let err = gateway
        .generate_infographic(
            "Editorial illustration",
            1,
            2,
            Arc::clone(&observer) as Arc<dyn ImageGenerationUsageObserver>,
        )
        .await
        .expect_err("401 must fail closed");

    assert!(!err.retryable());
    assert!(err.to_string().contains("Invalid API key"));
    let requests = server.await.unwrap();
    assert_eq!(requests.len(), 1);
    assert!(observer.observations.lock().unwrap().is_empty());
}

#[tokio::test]
async fn retryable_rate_limit_retries_inline_then_succeeds() {
    let rate_limit_body = json!({
        "error": {
            "message": "Rate limit exceeded",
            "code": 429
        }
    })
    .to_string();
    let ok_body = json!({
        "data": [{
            "b64_json": format!("data:image/webp;base64,{}", base64::engine::general_purpose::STANDARD.encode(b"recovered-bytes"))
        }],
        "usage": {"cost": 0.01}
    })
    .to_string();
    let (base_url, server) = spawn_stub_openrouter(vec![
        StubResponse {
            status: 429,
            headers: vec![],
            body: rate_limit_body,
        },
        StubResponse {
            status: 200,
            headers: vec![],
            body: ok_body,
        },
    ])
    .await;

    let gateway = test_gateway(&base_url, vec![DEFAULT_INFOGRAPHIC_IMAGE_MODEL.to_owned()]);
    let observer = Arc::new(RecordingUsageObserver::default());
    let image = gateway
        .generate_infographic(
            "Editorial illustration",
            1,
            2,
            Arc::clone(&observer) as Arc<dyn ImageGenerationUsageObserver>,
        )
        .await
        .expect("second inline attempt should succeed");

    assert_eq!(image.bytes, b"recovered-bytes");
    let requests = server.await.unwrap();
    assert_eq!(requests.len(), 2);
    assert_eq!(observer.observations.lock().unwrap().len(), 1);
}

#[test]
fn openrouter_endpoint_appends_images_generations_cleanly() {
    assert_eq!(
        openrouter_images_endpoint("https://openrouter.ai/api/v1")
            .unwrap()
            .as_str(),
        "https://openrouter.ai/api/v1/images/generations"
    );
    assert_eq!(
        openrouter_images_endpoint("https://openrouter.ai/api/v1/")
            .unwrap()
            .as_str(),
        "https://openrouter.ai/api/v1/images/generations"
    );
}

#[test]
fn model_list_strips_openrouter_prefix_and_deduplicates() {
    assert_eq!(
        resolve_models(
            " openrouter:meta/muse-image-2 ".to_owned(),
            Some("meta/muse-image-2".to_owned()),
        )
        .unwrap(),
        vec!["meta/muse-image-2"]
    );
}

#[test]
fn status_error_classification_matches_retry_and_fallback_policy() {
    let rate_limit = parse_openrouter_error(
        StatusCode::TOO_MANY_REQUESTS,
        br#"{"error":{"message":"slow down","code":429}}"#,
    );
    assert!(rate_limit.retryable());
    assert!(rate_limit.fallback_model_allowed());

    let missing_model = parse_openrouter_error(
        StatusCode::NOT_FOUND,
        br#"{"error":{"message":"model not found","code":404}}"#,
    );
    assert!(!missing_model.retryable());
    assert!(missing_model.fallback_model_allowed());

    let payment_required = parse_openrouter_error(
        StatusCode::PAYMENT_REQUIRED,
        br#"{"error":{"message":"insufficient credits","code":402}}"#,
    );
    assert!(!payment_required.retryable());
    assert!(!payment_required.fallback_model_allowed());
}

#[test]
fn config_ignores_retired_runware_env_vars_and_uses_openrouter_defaults() {
    use std::collections::HashMap;

    let env_map = HashMap::from([
        ("OPENROUTER_API_KEY", "sk-or-test"),
        ("INFOGRAPHIC_GENERATION_PROVIDER", "runware"),
        (
            "INFOGRAPHIC_GENERATION_MODEL",
            "bytedance:seedream@5.0-lite",
        ),
        ("RUNWARE_API_KEY", "stale-runware-key"),
    ]);
    let config = ImageGenerationGatewayConfig::from_lookup(|name| {
        env_map.get(name).map(|value| (*value).to_owned())
    })
    .expect("legacy Runware env vars must not break OpenRouter config");

    assert_eq!(
        config.openrouter_images_endpoint.as_str(),
        "https://openrouter.ai/api/v1/images/generations"
    );
    assert_eq!(
        config.infographic_models,
        vec![DEFAULT_INFOGRAPHIC_IMAGE_MODEL]
    );
    assert_eq!(config.site_favicon_model, DEFAULT_SITE_FAVICON_MODEL);
}

#[test]
fn config_requires_openrouter_api_key_and_honors_explicit_overrides() {
    use std::collections::HashMap;

    let missing_key = ImageGenerationGatewayConfig::from_lookup(|_| None)
        .expect_err("missing OPENROUTER_API_KEY must fail");
    assert!(matches!(
        missing_key,
        ImageGenerationError::InvalidConfiguration(_)
    ));

    let env_map = HashMap::from([
        ("OPENROUTER_API_KEY", "sk-or-test"),
        ("OPENROUTER_BASE_URL", "https://example.invalid/v1"),
        ("OPENROUTER_IMAGE_MODEL", "openrouter:meta/muse-image-2"),
        ("OPENROUTER_IMAGE_FALLBACK_MODEL", "recraft/recraft-v4"),
        ("SITE_FAVICON_IMAGE_MODEL", "recraft/recraft-v4.1-flash-v2"),
    ]);
    let config = ImageGenerationGatewayConfig::from_lookup(|name| {
        env_map.get(name).map(|value| (*value).to_owned())
    })
    .expect("explicit overrides should parse");

    assert_eq!(
        config.openrouter_images_endpoint.as_str(),
        "https://example.invalid/v1/images/generations"
    );
    assert_eq!(
        config.infographic_models,
        vec!["meta/muse-image-2", "recraft/recraft-v4"]
    );
    assert_eq!(config.site_favicon_model, "recraft/recraft-v4.1-flash-v2");
}

#[tokio::test]
async fn infographic_falls_back_to_configured_model_on_404() {
    let not_found = json!({
        "error": {
            "message": "Model not found",
            "code": 404
        }
    })
    .to_string();
    let ok_body = json!({
        "data": [{
            "b64_json": base64::engine::general_purpose::STANDARD.encode(b"fallback-image")
        }],
        "usage": {"cost": 0.008}
    })
    .to_string();
    let (base_url, server) = spawn_stub_openrouter(vec![
        StubResponse {
            status: 404,
            headers: vec![],
            body: not_found,
        },
        StubResponse {
            status: 200,
            headers: vec![],
            body: ok_body,
        },
    ])
    .await;

    let gateway = test_gateway(
        &base_url,
        vec![
            DEFAULT_INFOGRAPHIC_IMAGE_MODEL.to_owned(),
            "fallback/image-model".to_owned(),
        ],
    );
    let observer = Arc::new(RecordingUsageObserver::default());
    let image = gateway
        .generate_infographic(
            "Editorial illustration",
            1,
            2,
            Arc::clone(&observer) as Arc<dyn ImageGenerationUsageObserver>,
        )
        .await
        .expect("404 should fall back to configured secondary OpenRouter model");

    assert_eq!(image.bytes, b"fallback-image");
    let requests = server.await.unwrap();
    assert_eq!(requests.len(), 2);
    assert_eq!(requests[0]["model"], DEFAULT_INFOGRAPHIC_IMAGE_MODEL);
    assert_eq!(requests[1]["model"], "fallback/image-model");
    let observations = observer.observations.lock().unwrap();
    assert_eq!(observations.len(), 1);
    assert_eq!(observations[0].model, "fallback/image-model");
    assert_eq!(observations[0].response_cost_usd, Some(0.008));
}

#[derive(Debug)]
struct FailingUsageObserver;

impl ImageGenerationUsageObserver for FailingUsageObserver {
    fn observe(
        &self,
        _usage: ImageGenerationUsage,
    ) -> Pin<Box<dyn Future<Output = Result<(), String>> + Send + '_>> {
        Box::pin(async { Err("temporary database outage".to_owned()) })
    }
}

#[tokio::test]
async fn usage_observation_failure_never_triggers_duplicate_paid_openrouter_call() {
    let ok_body = json!({
        "data": [{
            "b64_json": base64::engine::general_purpose::STANDARD.encode(b"paid-once")
        }],
        "usage": {"cost": 0.01}
    })
    .to_string();
    let (base_url, server) = spawn_stub_openrouter(vec![StubResponse {
        status: 200,
        headers: vec![("x-generation-id", "gen-img-once")],
        body: ok_body,
    }])
    .await;

    let gateway = test_gateway(
        &base_url,
        vec![
            DEFAULT_INFOGRAPHIC_IMAGE_MODEL.to_owned(),
            "fallback/image-model".to_owned(),
        ],
    );
    let err = gateway
        .generate_infographic(
            "Editorial illustration",
            1,
            2,
            Arc::new(FailingUsageObserver),
        )
        .await
        .expect_err("usage observer failure must return error");

    assert!(matches!(err, ImageGenerationError::UsageObservation(_)));
    assert!(err.retryable());
    assert!(!err.inline_retry_allowed());
    assert!(!err.fallback_model_allowed());
    let requests = server.await.unwrap();
    assert_eq!(requests.len(), 1);
}

#[tokio::test]
async fn site_emblem_never_falls_back_to_infographic_models() {
    let not_found = json!({
        "error": {
            "message": "Model unavailable",
            "code": 404
        }
    })
    .to_string();
    let (base_url, server) = spawn_stub_openrouter(vec![StubResponse {
        status: 404,
        headers: vec![],
        body: not_found,
    }])
    .await;

    let gateway = test_gateway(
        &base_url,
        vec![
            DEFAULT_INFOGRAPHIC_IMAGE_MODEL.to_owned(),
            "fallback/image-model".to_owned(),
        ],
    );
    let observer = Arc::new(RecordingUsageObserver::default());
    let err = gateway
        .generate_site_emblem(
            "Minimalist badge",
            "example.com",
            9,
            Arc::clone(&observer) as Arc<dyn ImageGenerationUsageObserver>,
        )
        .await
        .expect_err("site emblem 404 must fail without falling back to infographic models");

    assert!(!err.retryable());
    let requests = server.await.unwrap();
    assert_eq!(requests.len(), 1);
    assert_eq!(requests[0]["model"], DEFAULT_SITE_FAVICON_MODEL);
}

#[tokio::test]
async fn http_200_embedded_error_is_retryable_and_records_observed_usage() {
    let embedded_error_with_usage = json!({
        "id": "gen-img-embedded-err",
        "data": [],
        "usage": {"cost": 0.005, "prompt_tokens": 12},
        "error": {"message": "Upstream gateway timeout", "code": 502}
    })
    .to_string();
    let ok_body = json!({
        "data": [{
            "b64_json": base64::engine::general_purpose::STANDARD.encode(b"recovered-after-embedded-502")
        }],
        "usage": {"cost": 0.01}
    })
    .to_string();
    let (base_url, server) = spawn_stub_openrouter(vec![
        StubResponse {
            status: 200,
            headers: vec![],
            body: embedded_error_with_usage,
        },
        StubResponse {
            status: 200,
            headers: vec![],
            body: ok_body,
        },
    ])
    .await;

    let gateway = test_gateway(&base_url, vec![DEFAULT_INFOGRAPHIC_IMAGE_MODEL.to_owned()]);
    let observer = Arc::new(RecordingUsageObserver::default());
    let image = gateway
        .generate_infographic(
            "Editorial illustration",
            1,
            2,
            Arc::clone(&observer) as Arc<dyn ImageGenerationUsageObserver>,
        )
        .await
        .expect("embedded 502 should retry inline and succeed");

    assert_eq!(image.bytes, b"recovered-after-embedded-502");
    let requests = server.await.unwrap();
    assert_eq!(requests.len(), 2);
    let observations = observer.observations.lock().unwrap();
    assert_eq!(observations.len(), 2);
    assert_eq!(observations[0].response_cost_usd, Some(0.005));
    assert_eq!(observations[1].response_cost_usd, Some(0.01));
}

#[test]
fn openrouter_endpoint_rejects_non_http_schemes() {
    assert!(openrouter_images_endpoint("ftp://openrouter.ai/api/v1").is_err());
    assert!(openrouter_images_endpoint("file:///tmp/openrouter").is_err());
}
