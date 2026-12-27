---
name: verify
description: Verify Newsly across client and server after changes, before handoff, or when asked to reproduce a regression.
---

# Verify Newsly across client and server

Read the repository AGENTS.md. Identify the expected observable result and reproduce the issue first when possible.

From the repository root, inspect the changed files and the applicable behavior in docs/laws. Read and execute each matching local guide even when invoked from the root.

- SwiftUI or Share Extension → client/newsly/.agents/skills/verify/SKILL.md
- API, admin, persistence or workers → rust/.agents/skills/verify/SKILL.md
- Shared contracts → run both and trace one fixture through the response and the rendered screen. Include contract drift checks from docs/coding-guidelines.md.
- Python extraction or evals → in the affected python package run Ruff, MyPy and focused tests per AGENTS.md. Replay a valid fixture and malformed input across the versioned contract.

Confirm relevant tests actually ran. Fix in-scope failures and repeat the failing scenario and adjacent checks. Report commands, expected and observed outcomes, evidence locations and any blocked or skipped checks. Distinguish simulated results from live behavior.
