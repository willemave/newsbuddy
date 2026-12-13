use newsly_contract_codegen::generate_clients;

const OPENAPI: &str = r##"{
  "openapi": "3.1.0",
  "info": {"title": "fixture", "version": "1"},
  "paths": {},
  "components": {"schemas": {
    "Status": {"type": "string", "enum": ["ready", "unknown"]},
    "ContentResultKind": {"type": "string", "enum": ["content"]},
    "NoActionResultKind": {"type": "string", "enum": ["no_action"]},
    "ContentResult": {
      "type": "object",
      "required": ["result_kind", "content_id"],
      "properties": {
        "result_kind": {"$ref": "#/components/schemas/ContentResultKind"},
        "content_id": {"type": "integer"}
      }
    },
    "NoActionResult": {
      "type": "object",
      "required": ["result_kind"],
      "properties": {
        "result_kind": {"$ref": "#/components/schemas/NoActionResultKind"},
        "reason": {"type": ["string", "null"]}
      }
    },
    "ResultUnion": {
      "oneOf": [
        {"$ref": "#/components/schemas/ContentResult"},
        {"allOf": [{"$ref": "#/components/schemas/NoActionResult"}]}
      ],
      "discriminator": {
        "propertyName": "result_kind",
        "mapping": {
          "content": "#/components/schemas/ContentResult",
          "no_action": "#/components/schemas/NoActionResult"
        }
      }
    },
    "RootDto": {
      "type": "object",
      "required": ["created_at", "described_status", "nullable_status", "request_id", "result", "status"],
      "properties": {
        "created_at": {"type": "string", "format": "date-time"},
        "described_status": {
          "description": "A required ref wrapped to carry a description.",
          "oneOf": [{"$ref": "#/components/schemas/Status"}]
        },
        "details": {"type": ["object", "null"], "additionalProperties": {}},
        "nullable_status": {
          "oneOf": [
            {"$ref": "#/components/schemas/Status"},
            {"type": "null"}
          ]
        },
        "send_email": {"type": "boolean"},
        "request_id": {"type": "string"},
        "result": {"$ref": "#/components/schemas/ResultUnion"},
        "status": {"$ref": "#/components/schemas/Status"},
        "tags": {"type": "array", "items": {"type": "string"}}
      }
    }
  }}
}"##;

const POLICY: &str = r#"
version = 1

[[enums]]
schema = "Status"
targets = ["app_swift", "share_swift"]
open = true

[[models]]
schema = "RootDto"
targets = ["app_swift", "share_swift"]

[[unions]]
schema = "ResultUnion"
targets = ["app_swift", "share_swift"]
discriminator = "result_kind"
open = true

[settings]
untyped_fields = ["RootDto.details"]
"#;

#[test]
fn fixture_preserves_swift_open_enums_dates_presence_and_escape_hatches() {
    let generated = generate_clients(OPENAPI, POLICY).expect("generate fixture clients");

    assert!(
        generated
            .app_swift_contracts
            .contains("case unknownRaw(String)")
    );
    assert!(
        generated
            .app_swift_models
            .contains("struct APIRoot: Codable")
    );
    assert!(generated.app_swift_models.contains("let createdAt: Date"));
    assert!(
        generated
            .app_swift_models
            .contains("let describedStatus: APIStatus")
    );
    assert!(
        !generated
            .app_swift_models
            .contains("let describedStatus: APIStatus?")
    );
    assert!(
        generated
            .app_swift_models
            .contains("let nullableStatus: APIStatus?")
    );
    assert!(
        generated
            .app_swift_models
            .contains("nullableStatus: APIStatus?,")
    );
    assert!(
        !generated
            .app_swift_models
            .contains("nullableStatus: APIStatus? = nil")
    );
    assert!(generated.app_swift_models.contains(
        "nullableStatus = try container.decode(APIStatus?.self, forKey: .nullableStatus)"
    ));
    assert!(
        generated
            .app_swift_models
            .contains("try container.encode(nullableStatus, forKey: .nullableStatus)")
    );
    assert!(
        generated
            .app_swift_models
            .contains("details: [String: AnyCodable]? = nil")
    );
    assert!(
        generated
            .app_swift_models
            .contains("enum APIResultUnion: Codable")
    );
    assert!(
        generated
            .app_swift_models
            .contains("case content(APIContentResult)")
    );
    assert!(
        generated
            .app_swift_models
            .contains("case unknown(String, AnyCodable)")
    );
    assert!(!generated.app_swift_models.contains("let resultKind:"));
    assert!(!generated.app_swift_models.contains("APIContentResultKind"));
    assert!(
        generated
            .app_swift_models
            .contains("let details: [String: AnyCodable]?")
    );
    assert!(
        generated
            .app_swift_models
            .contains("case requestId = \"request_id\"")
    );
    assert!(
        generated
            .share_swift_models
            .contains("struct APIRoot: Codable")
    );
}

#[test]
fn tagged_union_rejects_unconstrained_discriminator_collisions() {
    let openapi = OPENAPI.replace(
        "\"result_kind\": {\"$ref\": \"#/components/schemas/ContentResultKind\"}",
        "\"result_kind\": {\"type\": \"string\"}",
    );
    let error = generate_clients(&openapi, POLICY).expect_err("collision must fail");
    assert!(
        error
            .to_string()
            .contains("field result_kind collides with its discriminator")
    );
}

#[test]
fn tagged_union_rejects_language_case_collisions() {
    let openapi = OPENAPI
        .replace(
            "\"ContentResultKind\": {\"type\": \"string\", \"enum\": [\"content\"]}",
            "\"ContentResultKind\": {\"type\": \"string\", \"enum\": [\"no-action\"]}",
        )
        .replace(
            "\"content\": \"#/components/schemas/ContentResult\"",
            "\"no-action\": \"#/components/schemas/ContentResult\"",
        );
    let error = generate_clients(&openapi, POLICY).expect_err("case collision must fail");
    assert!(error.to_string().contains("Swift case-name collision"));
}

#[test]
fn unreviewed_arbitrary_json_fails_closed() {
    let policy = POLICY.replace("untyped_fields = [\"RootDto.details\"]", "");
    let error = generate_clients(OPENAPI, &policy).expect_err("untyped field must fail");
    assert!(
        error
            .to_string()
            .contains("untyped JSON requires an explicit allowlist entry")
    );
}

#[test]
fn optional_nonnullable_values_without_defaults_are_omitted_and_reject_null() {
    let api = OPENAPI.replace(
        "\"send_email\": {\"type\": \"boolean\"},",
        r##""send_email": {"type": "boolean"},
        "optional_status": {"$ref": "#/components/schemas/Status"},
        "optional_result": {"$ref": "#/components/schemas/ContentResult"},
        "optional_at": {"type":"string", "format":"date-time"},"##,
    );
    let generated = generate_clients(&api, POLICY).expect("generate optional nonnullable fixture");
    for swift in [&generated.app_swift_models, &generated.share_swift_models] {
        assert!(swift.contains("optionalStatus: APIStatus? = nil"));
        assert!(swift.contains("optionalResult: APIContentResult? = nil"));
        assert!(swift.contains("optionalAt: Date? = nil"));
        assert!(swift.contains("optionalStatus = container.contains(.optionalStatus) ? try container.decode(APIStatus.self, forKey: .optionalStatus) : nil"));
        assert!(
            swift
                .contains("try container.encodeIfPresent(optionalResult, forKey: .optionalResult)")
        );
        assert!(swift.contains("if container.contains(.optionalAt)"));
        assert!(swift.contains(
            "let optionalAtRaw = try container.decode(String.self, forKey: .optionalAt)"
        ));
        assert!(swift.contains(
            "try container.encodeIfPresent(optionalAt.map(ServerDate.format), forKey: .optionalAt)"
        ));
        // Existing defaulted primitive inputs retain their reviewed defaults.
        assert!(swift.contains("sendEmail: Bool = false"));
        assert!(!swift.contains("sendEmail: Bool?"));
    }
}

fn reviewed_payload_policy() -> String {
    POLICY.replace(
        "untyped_fields = [\"RootDto.details\"]",
        "untyped_fields = [\"RootDto.details\", \"RootDto.send_email\"]",
    )
}

#[test]
fn bare_json_requires_review_at_each_container_depth() {
    let reviewed = reviewed_payload_policy();
    for schema in [
        r"{}",
        r#"{"type":"array","items":{}}"#,
        r#"{"type":"object","additionalProperties":true}"#,
        r#"{"type":"object","additionalProperties":{"type":"array","items":{}}}"#,
        r#"{"allOf":[{}]}"#,
        r#"{"oneOf":[{},{"type":"null"}]}"#,
    ] {
        let api = OPENAPI.replace(
            "\"send_email\": {\"type\": \"boolean\"}",
            &format!("\"send_email\": {schema}"),
        );
        let error = generate_clients(&api, POLICY).expect_err("unreviewed JSON must fail closed");
        assert!(
            error
                .to_string()
                .contains("RootDto.send_email: untyped JSON")
        );
        generate_clients(&api, &reviewed).expect("reviewed field is valid on both targets");
    }
}

#[test]
fn reviewed_optional_json_can_be_omitted_without_a_dictionary_default() {
    let api = OPENAPI.replace(
        "\"send_email\": {\"type\": \"boolean\"}",
        "\"send_email\": {}",
    );
    let generated = generate_clients(&api, &reviewed_payload_policy()).unwrap();
    for swift in [generated.app_swift_models, generated.share_swift_models] {
        assert!(swift.contains("sendEmail: AnyCodable? = nil"));
        assert!(swift.contains("try container.encodeIfPresent(sendEmail, forKey: .sendEmail)"));
    }
}

#[test]
fn references_to_target_excluded_unions_fail_in_both_clients() {
    for target in ["app_swift", "share_swift"] {
        let policy = POLICY.replace(
            "schema = \"ResultUnion\"\ntargets = [\"app_swift\", \"share_swift\"]",
            &format!("schema = \"ResultUnion\"\ntargets = [\"{target}\"]"),
        );
        let error =
            generate_clients(OPENAPI, &policy).expect_err("union must exist on both targets");
        assert!(
            error
                .to_string()
                .contains("union ResultUnion is not emitted")
        );
    }
}
