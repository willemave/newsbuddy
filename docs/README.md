# Docs Index

This folder is organized into product/design/security principles, canonical behavioral laws, durable system references, and historical change context.

## Core principles and laws

- [`docs/PRODUCT.md`](PRODUCT.md) — product principles and tradeoffs
- [`docs/DESIGN.md`](DESIGN.md) — visual design system, typography, chrome, and form-factor layouts
- [`docs/SECURITY.md`](SECURITY.md) — threat model, trust boundaries, explicit non-goals, and known gaps
- [`docs/laws/`](laws/README.md) — canonical behavioral invariants

## Architecture, engineering, and operations

- [`docs/architecture.md`](architecture.md) — canonical system architecture reference
- [`docs/coding-guidelines.md`](coding-guidelines.md) — Rust/Python boundaries, test expectations, and release commands
- [`docs/coding-guidelines-ios.md`](coding-guidelines-ios.md) — SwiftUI state, lifecycle, and token enforcement conventions
- [`docs/operations/vendor-costs.md`](operations/vendor-costs.md) — active models, provider inventory, and cost accounting
- [`docs/runbooks/ingestion-regression-prevention.md`](runbooks/ingestion-regression-prevention.md) — ingestion regression runbook
- [`docs/library/`](library/) — durable guides, integrations, operations, and reference material (start with [`docs/library/operations/command-index.md`](library/operations/command-index.md))
- `docs/generate_architecture.sh` — thin Codex wrapper for `docs/architecture.md`
- `scripts/architecture_guard.sh` — targeted guard checks for architecture hardening seams

## History and point-in-time context

- [`docs/log.md`](log.md) — dated implementation and validation log
- [`docs/initiatives/`](initiatives/README.md) — point-in-time plans, specs, and research docs

Useful reading commands:

```bash
find docs/laws -type f -name '*.md' | sort | xargs cat
find docs/initiatives -type f -name '*.md' | sort | xargs cat
```

Useful regeneration commands:

```bash
./docs/generate_architecture.sh
```
