---
name: verify
description: Verify Newsly iOS or Share Extension after changes, before handoff, or when asked to reproduce a regression.
---

# Verify Newsly iOS or Share Extension

Read the repository AGENTS.md. Identify the expected observable result and reproduce the issue first when possible.

From client/newsly, confirm a disposable simulator with `xcrun simctl list devices available`. Check the API is local and test data is isolated before authenticated flows. See docs/coding-guidelines.md at repo root for smoke stack port overrides.

    xcodebuild test -project newsly.xcodeproj -scheme newsly -destination 'platform=iOS Simulator,OS=latest,name=iPhone 17' -only-testing:newslyUITests

Substitute an available destination. Launch the changed build and drive the affected screen using a matching Maestro/flows scenario or simulator controls. For example, follow a long chat through scrolling and reopening. Check the final selection, text and scroll position. Exercise an empty or failed response and recovery. For sharing, start from the host share sheet and check the imported item. Capture redacted screenshots and compare relevant baselines.

Confirm relevant tests actually ran. Fix in-scope failures and repeat the failing scenario and adjacent checks. Report commands, expected and observed outcomes, evidence locations and any blocked or skipped checks. Distinguish simulated results from live behavior.
