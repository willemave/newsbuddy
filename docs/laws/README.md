# Newsly Laws

These documents define the product behavior and invariants that must survive refactors. They focus on outcomes and guarantees while sibling docs own principles and implementation details:

- [`docs/PRODUCT.md`](../PRODUCT.md) — high-level product principles and tradeoffs
- [`docs/DESIGN.md`](../DESIGN.md) — visual design system, typography, chrome, and form-factor layouts
- [`docs/SECURITY.md`](../SECURITY.md) — threat model, trust boundaries, explicit non-goals, and known gaps
- [`docs/architecture.md`](../architecture.md) — system design and runtime architecture
- [`docs/coding-guidelines.md`](../coding-guidelines.md) & [`docs/coding-guidelines-ios.md`](../coding-guidelines-ios.md) — Rust and Swift implementation conventions
- [`docs/operations/vendor-costs.md`](../operations/vendor-costs.md) — active models, provider inventory, and cost accounting

## Authoring rules

- Aim for 10 to 20 behavioral laws per area as a writing target; consolidate overlapping prose before adding a new law.
- **Keep law IDs stable.** Tests, commit messages, and code comments reference law IDs (for example `B1`, `C14`, `K19`, `P27`). Never renumber existing laws to fill gaps (`C18` is intentionally vacant).
- Keep laws behavioral rather than structural: put visual/pixel details in `DESIGN.md`, security threat modeling in `SECURITY.md`, and active model/table names in `architecture.md` or `operations/vendor-costs.md`.
- A behavior change updates its law and tests in the same change. A bug fix restores the law unless the intended behavior has changed. When code and a law disagree, call out the mismatch and resolve it.

## Areas

- [Accounts and onboarding](accounts-and-onboarding.md)
- [Content and reading](content-and-reading.md)
- [Briefing](briefing.md)
- [Knowledge and Learning](knowledge-and-learning.md)
- [Chat](chat.md)
- [Sharing and sources](sharing-and-sources.md)
- [Audio and voice](audio-and-voice.md)
- [Processing and reliability](processing-and-reliability.md)
