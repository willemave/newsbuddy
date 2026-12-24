# Newsly Product Principles

Newsly is a calm, personal reading and learning app for News, Articles, and Podcasts. These principles govern product tradeoffs and new features before detailed invariants exist in [`docs/laws/`](laws/README.md).

## 1. A finite edition, not an infinite feed

- **Briefing is a bounded reading edition.** Readers move through a finite set of unread stories, articles, and podcasts, marking progress as they go, and can reach a genuine caught-up state.
- **Two distinct read models.** Fast-scan short-form News and deep long-form Articles/Podcasts have different rhythms, layouts, and lifecycle rules. Keep their identities separate even when they cover the same event, bridged by explicit links rather than collapsed into one generic feed.
- **Knowledge is a deliberate durable library.** Saving is intentional and persists independently of inbox read state. A saved source anchors its related chats, Learning Decks, and narrations in one place.

## 2. The complete loop: read, save, ask, listen, learn

- **Reading is only half the product.** Every tier supports the same five actions: read the work, save it to Knowledge, ask follow-up questions in an attached chat without losing your place, listen to a grounded spoken adaptation, or generate a Learning Deck.
- **AI must teach and clarify, never pad.** News prose stays newspaper-brief. Article and podcast summaries lead with the central argument and strongest evidence. Learning Decks teach a source's core mechanism through a concrete running example rather than summarizing it, and never invent numbers, results, or quotes.
- **Every claim stays grounded.** Links, citations, discussions, audio chapters, and chat answers trace back to real, user-visible sources.

## 3. Honest personalization and editorial restraint

- **Never silently suppress on the user's behalf.** Editorial `interest_score` (1–5) varies visual prominence in the Articles and Podcasts grid, never feed order or inclusion, and is never labeled "for you." Only the user's own explicit plain-language News Filter excludes upcoming News, and excluded or deferred stories remain inspectable.
- **Useful counts, zero vanity mechanics.** Counts that help a reader decide what to open (unread counts, distinct-publisher source counts, discussion comment counts, reading time/duration) belong on screen. Streaks, engagement scores, preset prompt chips, and gamified nudges do not.
- **One surface per job.** Detail opens one reading surface that switches in place between stored text and the original page (no duplicate Safari buttons). One News view is either clustered story rows or composed Briefing prose, never both mixed together.

## 4. Server authority, honest state, and thin clients

- **PostgreSQL is the source of truth.** Clients render server-owned state, use local snapshots only for cold starts and continuity, and never fabricate completion, unread counts, or publication dates (ingestion time never substitutes for publication date).
- **Failures stay truthful and isolated.** One broken feed, missing embedding, or failed enrichment cannot hide healthy siblings or leave a tier stuck preparing forever. Cancellation is distinct from failure, and recoverable errors preserve readable content.

## 5. Cost-aware defaults and clean deletion

- **Tiered model routing.** Routine background pipelines (extraction summaries, news processing, briefing composition, embeddings, filtering) default to fast, low-cost models. Interactive Chat and Learning Decks default to higher-reasoning models. Explicit user or operator overrides remain authoritative, and durable results are reused rather than regenerated.
- **Delete obsolete paths instead of accumulating toggles.** Retire dead internal code and one-off settings cleanly rather than layering compatibility flags. Keep temporary compatibility only when installed-client compatibility windows require it (`P12`, `C14`), or when a user-facing mode is a deliberate product choice (such as News Stories rows versus Briefing prose).
