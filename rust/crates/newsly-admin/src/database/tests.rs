use super::*;

#[test]
fn sql_guard_accepts_one_select_or_with_statement() {
    assert_eq!(
        validate_read_only_query(" SELECT 1; ").expect("select should pass"),
        "SELECT 1;"
    );
    assert_eq!(
        validate_read_only_query("WITH value AS (SELECT 1) SELECT * FROM value")
            .expect("with query should pass"),
        "WITH value AS (SELECT 1) SELECT * FROM value"
    );
}

#[test]
fn sql_guard_rejects_every_non_query_statement_class() {
    for sql in [
        "INSERT INTO users(id) VALUES (1)",
        "UPDATE users SET email = NULL",
        "DELETE FROM users",
        "MERGE INTO users USING other ON false WHEN NOT MATCHED THEN INSERT DEFAULT VALUES",
        "CREATE TABLE surprise(id int)",
        "ALTER TABLE users ADD COLUMN surprise int",
        "DROP TABLE users",
        "TRUNCATE users",
        "COPY users TO STDOUT",
        "CALL refresh_everything()",
        "BEGIN",
        "COMMIT",
        "ROLLBACK",
        "EXPLAIN SELECT * FROM users",
    ] {
        assert!(validate_read_only_query(sql).is_err(), "accepted {sql}");
    }
}

#[test]
fn sql_guard_rejects_writable_ctes_and_select_into() {
    for sql in [
        "WITH doomed AS (DELETE FROM users RETURNING id) SELECT * FROM doomed",
        "WITH changed AS (UPDATE users SET email = NULL RETURNING id) SELECT * FROM changed",
        "WITH added AS (INSERT INTO users DEFAULT VALUES RETURNING id) SELECT * FROM added",
        "SELECT * INTO copied_users FROM users",
    ] {
        assert!(validate_read_only_query(sql).is_err(), "accepted {sql}");
    }
}

#[test]
fn sql_guard_rejects_side_effecting_or_host_inspection_functions() {
    for sql in [
        "SELECT set_config('statement_timeout', '0', false)",
        "SELECT pg_advisory_lock(42)",
        "SELECT pg_terminate_backend(42)",
        "SELECT pg_read_file('/etc/passwd')",
        "SELECT dblink_exec('remote', 'DELETE FROM users')",
        "SELECT pg_catalog.\"set_config\"('statement_timeout', '0', false)",
        "SELECT lo_export(42, '/tmp/export')",
    ] {
        assert!(validate_read_only_query(sql).is_err(), "accepted {sql}");
    }
}

#[test]
fn scanner_ignores_keywords_and_semicolons_in_literals_identifiers_and_comments() {
    let sql = r#"
        /* DELETE; /* nested UPDATE */ */
        SELECT
            'INSERT; DROP' AS "delete",
            $$COPY users; UPDATE users$$ AS text,
            $tag$COMMIT;$tag$ AS other
        -- TRUNCATE users;
    "#;
    let scan = scan_sql(sql).expect("quoted input should scan");
    assert_eq!(scan.statement_delimiters, 0);
    assert_eq!(scan.tokens.first().map(String::as_str), Some("SELECT"));
    assert!(!scan.tokens.iter().any(|token| is_forbidden_token(token)));
    assert!(validate_read_only_query(sql).is_ok());
}

#[test]
fn scanner_distinguishes_standard_and_escape_strings() {
    assert!(validate_read_only_query(r"SELECT E'quote\' ; still text' AS value").is_ok());
    let scan = scan_sql(r"SELECT '\'; DELETE FROM users")
        .expect("standard string should close after the quote");
    assert!(
        scan.tokens.iter().any(|token| token == "DELETE"),
        "a backslash in a standard string must not hide statement separators"
    );
}

#[test]
fn sql_guard_rejects_a_second_statement_after_comments_or_literals() {
    for sql in [
        "SELECT ';' AS punctuation; SELECT 2",
        "SELECT 1; /* comment */ DELETE FROM users",
        "SELECT 1;;",
    ] {
        assert!(validate_read_only_query(sql).is_err(), "accepted {sql}");
    }
}

#[test]
fn redaction_is_recursive_and_cells_are_bounded() {
    let value = json!({
        "nested": {"access_token": "secret-token"},
        "message": "Authorization: Bearer actual-secret",
        "safe": "visible",
    });
    assert_eq!(
        redact_value(value),
        json!({
            "nested": {"access_token": REDACTED},
            "message": REDACTED,
            "safe": "visible",
        })
    );
    assert_eq!(
        bound_value(Value::String("x".repeat(MAX_CELL_BYTES))),
        Value::String(TRUNCATED_CELL.to_owned())
    );
}

#[sqlx::test(migrations = false)]
async fn query_results_are_bounded_and_sensitive_columns_are_redacted(pool: PgPool) {
    let result = run_query(
        &pool,
        "SELECT value, 'secret'::text AS access_token FROM generate_series(1, 4) AS value",
        2,
        false,
    )
    .await
    .expect("bounded query should succeed");

    assert_eq!(result.row_count, 2);
    assert!(result.truncated);
    assert_eq!(result.truncation_reason.as_deref(), Some("row_limit"));
    assert_eq!(
        result.rows[0]["access_token"],
        Value::String(REDACTED.to_owned())
    );
}

#[sqlx::test(migrations = false)]
async fn catalog_and_explain_commands_return_typed_bounded_results(pool: PgPool) {
    sqlx::query(
        r"
        CREATE TABLE operator_catalog_fixture (
            id bigint PRIMARY KEY,
            payload text NOT NULL DEFAULT 'fixture',
            optional boolean
        )
        ",
    )
    .execute(&pool)
    .await
    .expect("fixture table should be created");
    sqlx::query(
        "CREATE VIEW operator_catalog_view AS SELECT id, payload FROM operator_catalog_fixture",
    )
    .execute(&pool)
    .await
    .expect("fixture view should be created");

    let tables = list_tables(&pool, "public", 1)
        .await
        .expect("table catalog should load");
    assert_eq!(tables.count, 1);
    assert!(tables.truncated);
    assert_eq!(tables.tables[0].name, "operator_catalog_fixture");

    let schema = describe_schema(&pool, "public", Some("operator_catalog_fixture"), 10)
        .await
        .expect("table schema should load");
    assert_eq!(schema.count, 1);
    assert_eq!(schema.tables[0].columns.len(), 3);
    assert!(schema.tables[0].columns[0].primary_key);
    assert!(!schema.tables[0].columns[1].nullable);

    let explained = explain_query(&pool, "SELECT id FROM operator_catalog_fixture")
        .await
        .expect("read-only plan should load");
    assert_eq!(explained.format, "postgresql-json");
    assert!(!explained.analyzed);
    assert!(explained.plan.is_array());
}

#[sqlx::test(migrations = false)]
async fn postgres_read_only_transaction_blocks_mutating_functions(pool: PgPool) {
    sqlx::query("CREATE SEQUENCE operator_guard_fixture")
        .execute(&pool)
        .await
        .expect("fixture sequence should be created");

    let error = run_query(&pool, "SELECT nextval('operator_guard_fixture')", 10, false)
        .await
        .expect_err("mutating function must fail inside a read-only transaction");
    assert!(matches!(error, DatabaseOperatorError::Sqlx(_)));
    let value = sqlx::query_scalar::<_, i64>("SELECT last_value FROM operator_guard_fixture")
        .fetch_one(&pool)
        .await
        .expect("fixture should remain readable");
    assert_eq!(value, 1);
}

#[sqlx::test(migrations = false)]
async fn duplicate_query_columns_require_distinct_aliases(pool: PgPool) {
    for (sql, raw) in [
        ("SELECT 17 AS count, 12 AS count", false),
        ("SELECT 17, 12 WHERE false", true),
    ] {
        let result = run_query(&pool, sql, 1, raw).await;
        assert!(matches!(
            result,
            Err(DatabaseOperatorError::DuplicateColumns)
        ));
    }
    let named = run_query(&pool, r#"SELECT 17 AS total, 12 AS "Total""#, 1, false)
        .await
        .unwrap();
    assert_eq!(named.rows[0]["total"], 17);
    assert_eq!(named.rows[0]["Total"], 12);
}
