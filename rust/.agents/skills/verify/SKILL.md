---
name: verify
description: Verify Newsly Rust API, admin or queue after changes, before handoff, or when asked to reproduce a regression.
---

# Verify Newsly Rust API, admin or queue

Read the repository AGENTS.md. Identify the expected observable result and reproduce the issue first when possible.

From rust, identify the owning package using `cargo metadata --no-deps --format-version 1`. Set pkg to its package name and run:

    cargo fmt --all --check
    cargo clippy --locked -p "$pkg" --all-targets -- -D warnings
    cargo test --locked -p "$pkg"

Use isolated local PostgreSQL for integration coverage. Follow docs/coding-guidelines.md from repo root for scripts/smoke_local_staging.sh and its image prerequisites. Exercise the changed route with a fixture and malformed input. Assert status, body and persisted state via a fresh read. For queues simulate lease loss and retry in integration tests and assert only one final result. For admin pages click through the local form and refresh. Check contract drift for wire changes. Never sync production data for verification.

Confirm relevant tests actually ran. Fix in-scope failures and repeat the failing scenario and adjacent checks. Report commands, expected and observed outcomes, evidence locations and any blocked or skipped checks. Distinguish simulated results from live behavior.
