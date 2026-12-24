# Initiatives

Change-oriented docs that used to live under `docs/plans/`, `docs/specs/`, `docs/research/`, and `docs/agent-plans/` live here.

## Layout

- Initiatives may use either a dated flat file (`YYYY-MM-DD-topic-kind.md`) or a topic folder with sortable prefixes (`10-design.md`, `20-plan.md`, `30-summary.md`).
- Canonical shipped behavior belongs in [`docs/laws/`](../laws/README.md); visual, product, and security principles belong in [`docs/DESIGN.md`](../DESIGN.md), [`docs/PRODUCT.md`](../PRODUCT.md), and [`docs/SECURITY.md`](../SECURITY.md).

## Authority and status

Initiative documents preserve point-in-time change context. Current product
invariants live in `docs/laws/`, the system design lives in
`docs/architecture.md`, active models and vendor rates live in
`docs/operations/vendor-costs.md`, and dated implementation records live in
`docs/log.md`.

## Concat command

```bash
find docs/initiatives -type f -name '*.md' | sort | xargs cat
```
