# Vendor Cost Accounting & Active Model Inventory

Consolidated reference for Newsly's configured providers, live production models,
published variable rates, and accounting rules. Historical catalog snapshots
remain immutable in SQLx migrations (`20260927000000_vendor_pricing.sql`,
`20260930000000_resource_price_catalog.sql`,
`20261222000000_skip_image_generation_token_pricing.sql`,
`20261223000001_provider_model_updates.sql`).

## Active providers and models (verified 2026-12-28)

Verified against Rust defaults, live lab model catalogs, and production runtime configuration.

### Active in production pipelines

| Provider | Model / resource | Workloads | Env override / owner |
| --- | --- | --- | --- |
| OpenAI | `gpt-6-luna` | Summarization, news processing & relevant links, discussions, Briefing compose/naming, content analysis, share actions, audio scripts, tweet suggestions | `SUMMARIZATION_MODEL`, `NEWS_PROCESSING_MODEL`, `BRIEFING_MODEL`, `CONTENT_ANALYSIS_MODEL`, `LLM_TASK_MODEL`, `AUDIO_EPISODE_MODEL`, `TWEET_SUGGESTION_MODEL` |
| OpenAI | `gpt-6.2-sol` | Default interactive chat (new sessions and missing-model fallback); admin evals (`smart_openai`) | `newsly-db/src/chat.rs` (`DEFAULT_CHAT_MODEL`) |
| OpenAI | `gpt-6.3-astra` | Admin summary eval flagship option (`flagship_openai`) | `newsly-api/src/admin_evals.rs` |
| OpenAI | `gpt-transcribe` | Podcast and media audio transcription | Fixed in `newsly-providers/src/openai_transcription.rs` |
| OpenRouter | `qwen/qwen3-embedding-8b` | News and Briefing lens embeddings | `NEWS_EMBEDDING_MODEL`, `BRIEFING_CATEGORY_EMBEDDING_MODEL` |
| OpenRouter (TypeSafe) | `typesafe/jev-1.16` -> `typesafe/jev-1.16-20261216` (`/api/v1/decisions`) | Briefing category assignment and personal News filter (admission + preview; recorded under `openrouter` and `typesafe` through the same OpenRouter endpoint) | `newsly-providers/src/openrouter_decisions.rs` |
| OpenRouter (Fireworks Ultrafast ZDR) | `deepseek/deepseek-v4.1-flash-1214` (`order`/`only`: `fireworks/ultrafast`, `baseten/fast`, `modal/fast`) | Onboarding audio planning, onboarding lane discovery, weekly feed discovery (`fast_discover`), Briefing Dig summarization (`usage.cost`, `provider_reported`) | `ONBOARDING_MODEL`, `BRIEFING_DIG_MODEL`; `newsly-providers/src/openrouter.rs`, `onboarding_model.rs`, `briefing_dig.rs` |
| OpenRouter | `anthropic/claude-sonnet-5.6` | Learning Deck generation, Claude tweet suggestions, OpenRouter chat default, admin evals (`claude_sonnet`) | `LEARNING_DECK_MODEL`, `TWEET_SUGGESTION_ANTHROPIC_MODEL`; `newsly-worker/src/learning_deck/agent.rs` |
| OpenRouter | `anthropic/claude-opus-5.6` | Claude chat provider selection (`llm_provider = "anthropic"`), admin evals (`smart_claude`) | `newsly-api/src/chat.rs`, `newsly-api/src/admin_evals.rs` |
| OpenRouter | `meta/muse-image-2` | Article and podcast 16:9 artwork (`usage.cost` = `$0.010`/image) | `OPENROUTER_IMAGE_MODEL`; `newsly-providers/src/image_generation.rs` |
| OpenRouter | `recraft/recraft-v4.1-flash-v2` | Site favicon 1:1 emblem fallback (`usage.cost` = `$0.007`/image) | `SITE_FAVICON_IMAGE_MODEL`; `newsly-providers/src/image_generation.rs` |
| ElevenLabs | `eleven_v4_turbo` | Audio episode TTS synthesis (`rust_worker_audio_episode`, `AudioEpisodeGateway`; upgraded from `eleven_flash_v2_5` at the same `$0.04`/1k char rate with 100k char limit and 90+ languages) | `ELEVENLABS_NARRATION_TTS_MODEL`; `newsly-worker/src/config.rs` |
| E2B | `newsly-agent` template | Task-scoped sandboxes for Learning Decks and lazy chat execution tools | `NEWSLY_TASK_SANDBOX_TEMPLATE_ID` |
| Exa | `search` | Chat web search and onboarding discovery | `EXA_API_KEY`; `newsly-providers/src/exa.rs` |
| Firecrawl | `scrape-v2` | Paid HTML extraction fallback | `FIRECRAWL_API_KEY`, `FIRECRAWL_CREDIT_COST_USD` |
| X (API v2) | `posts.read` / user bookmarks | X bookmark sync and URL analysis (`X_APP_BEARER_TOKEN` with active `TWITTER_AUTH_TOKEN` fallback) | `newsly-worker/src/config.rs`, `newsly-providers/src/x_sync.rs` |
| Self-hosted | `document_extractor` (`static_readability`, `crawl4ai`, `policy-v1`), `yt-dlp` / `bgutil` | Primary web extraction and media fetching (zero external vendor charge; host infrastructure accounted separately) | `DOCUMENT_EXTRACTOR_URL`, `YOUTUBE_PO_TOKEN_BASE_URL` |

### Retired providers and unused code paths

- **Direct Google LLM (`ModelProvider::Google` / `GOOGLE_API_KEY` / `GEMINI_API_KEY`):** Removed from `newsly-providers`, `newsly-worker`, and `.env.example` (direct Google image generation was already retired on 2026-12-21). Historical Google chat sessions remain readable in history but reject new messages until switched to an active provider. Only unauthenticated server-side Google `s2/favicons` fallback remains active.
- **Direct Anthropic LLM (`ModelProvider::Anthropic` / `ANTHROPIC_API_KEY`):** Removed from `newsly-providers`, `newsly-worker`, and `.env.example`. All Claude workloads (Learning Decks, Claude chat, Claude tweet suggestions, admin evals) route through OpenRouter with ZDR and exact `provider_reported` billing. Historical direct-Anthropic chat sessions remain readable in history and can be switched to an active provider via session update; `PUT /api/integrations/llm/anthropic` returns a validation error explaining direct Anthropic keys are retired.
- **OpenRouter DeepSeek (`deepseek/deepseek-v4-flash`):** Removed from chat defaults and admin evals.
- **Unused legacy narration path (`ContentMiscGateway::synthesize_narration_mp3`):** Deleted (zero callers; `AudioEpisodeGateway` owns ElevenLabs audio episodes).
- **Runware:** Retired on 2026-12-21 (`98837347`; last production call 2026-12-18). Legacy `RUNWARE_API_KEY`, `RUNWARE_API_URL`, and `INFOGRAPHIC_GENERATION_*` env vars are ignored with a startup warning.
- **ElevenLabs conversational voice agent & STT:** Retired from code; legacy `ELEVENLABS_AGENT_*`, `ELEVENLABS_STT_*`, `ELEVENLABS_TTS_MODEL` (superseded by `ELEVENLABS_NARRATION_TTS_MODEL`), and `VOICE_*` keys remain unused in older `.env` files.
- **Other unused legacy `.env` keys:** `CEREBRAS_API_KEY`, `HF_TOKEN`, `LANGFUSE_*`, `USE_LOCAL_WHISPER`, `WHISPER_*`, `SQLITE_*`, `REDDIT_USERNAME`, `REDDIT_PASSWORD`. Keep `TWITTER_AUTH_TOKEN` (live X bearer fallback).

## Catalog, triggers, and pricing rules

`vendor_usage_records` records every observed external call and sandbox run.
`vendor_token_price_rates` prices measured tokens and
`vendor_resource_price_rates` prices measured non-token units, selecting the
latest matching rate at the usage timestamp. These are published estimates, not
invoices; account discounts, credits, taxes, and fixed infrastructure or
subscription fees require separate reconciliation.

- **Trigger behavior:** Token pricing runs in a PostgreSQL `BEFORE INSERT`
  trigger (`price_vendor_token_usage()`) gated on verified Rust operation names.
  Renaming or adding a token-consuming OpenAI operation must update that
  allowlist or remain unpriced. Since `20261222000000_skip_image_generation_token_pricing.sql`,
  the trigger skips `image_generation.%` operations so unpriced OpenRouter image
  rows preserve `missing_provider_cost` rather than falling into token pricing.
- **Provider-reported costs take precedence:** OpenRouter response `usage.cost`
  is the [amount charged to the account](https://openrouter.ai/docs/cookbook/administration/usage-accounting),
  distinct from upstream inference cost; finite nonnegative values (including
  zero) are stored as `provider_reported` and bypass list estimates.
- **Unknown stays unknown (`P27`):** Missing, null, negative, or malformed
  provider costs, unknown models, endpoint/tier mismatches, and incomplete
  meters stay `NULL` (`cost_usd`), making aggregate totals unknown while
  separately surfacing the priced subtotal, estimate portions, and unpriced
  count. Never backfill historical null costs from newer prices.

### Published USD rates (updated 2027-01-01)

| Provider / model | Published USD rate | Applicability and evidence |
| --- | --- | --- |
| OpenAI `gpt-6-luna` | Per 1M tokens: input `0.10`, cache read `0.01`, cache write `0.125`, output `0.50` | [Model sheet](https://developers.openai.com/api/docs/models/gpt-6-luna); Responses endpoint, standard tier (`2x` Fast/Priority, `0.5x` Batch/Flex; `>272k` input uses `2x` input/cache, `1.5x` output) |
| OpenAI `gpt-6.2-sol` | Per 1M tokens: input `2.00`, cache read `0.10`, cache write `2.50`, output `10.00` | [Model sheet](https://developers.openai.com/api/docs/models/gpt-6.2-sol); Responses endpoint (`2x` Fast/Priority, `0.5x` Batch; `>272k` input uses `2x` input/cache, `1.5x` output) |
| OpenAI `gpt-6.3-astra` | Per 1M tokens: input `8.00`, cache read `0.40`, cache write `10.00`, output `40.00` | [Model sheet](https://developers.openai.com/api/docs/models/gpt-6.3-astra); Responses endpoint (`2x` Fast/Priority, `0.5x` Batch; `>272k` input uses `2x` input/cache, `1.5x` output) |
| OpenAI `gpt-6.1-sol` / `gpt-6-sol` (historical) | Per 1M tokens: input `2.00`, cache read `0.10`/`0.20`, cache write `2.50`, output `10.00` | Retained in `vendor_token_price_rates` for historical observations |
| OpenRouter `typesafe/jev-1.16` | `$0.042`/1M input tokens, `$0` output (`usage.cost`) | [Model sheet](https://openrouter.ai/typesafe/jev-1.16); `/api/v1/decisions` ZDR (`provider_reported`; returned from `$0.021`/1M launch discount to `$0.042`/1M on `2027-01-01 00:00 UTC`) |
| OpenRouter `deepseek/deepseek-v4.1-flash-1214` (Fireworks Ultrafast ZDR) | Fireworks Ultrafast `$0.375`/`$1.50` per 1M (`baseten/fast` `$0.50`/`$2.00`, `modal/fast` `$0.25`/`$1.00`; `usage.cost`) | Provider-reported charge from OpenRouter ZDR routing (`provider_reported`) |
| OpenRouter `anthropic/claude-sonnet-5.6` / `claude-opus-5.6` | Sonnet `$2`/`$10` per 1M, Opus `$4`/`$20` per 1M (`usage.cost`) | Provider-reported charge from OpenRouter ZDR routing |
| OpenRouter `qwen/qwen3-embedding-8b` | `0.01`/1M input tokens, `0` output | [Embedding catalog](https://openrouter.ai/api/v1/embeddings/models); no inferred cache discount |
| OpenRouter `meta/muse-image-2` | `$0.010`/image (`usage.cost`) | Provider-reported charge from `/api/v1/images/generations` |
| OpenRouter `recraft/recraft-v4.1-flash-v2` | `$0.007`/image (`usage.cost`) | Provider-reported charge from `/api/v1/images/generations` |
| OpenAI `gpt-transcribe` | `$0.0045`/audio minute | [Model sheet](https://developers.openai.com/api/docs/models/gpt-transcribe); measured duration only, standard direct endpoint |
| ElevenLabs `eleven_v4_turbo`, Flash/Turbo & v3 Conversational | `$0.04`/1,000 characters | [API pricing](https://elevenlabs.io/pricing/api); `eleven_v4_turbo` in `20261223000001_provider_model_updates.sql` |
| ElevenLabs `eleven_v4`, Multilingual v2 & v3 | `$0.08`/1,000 characters | Same API sheet; successful synthesis input characters |
| E2B sandbox | `$0.000014`/vCPU-s + `$0.0000045`/GiB-s (`$0.000037`/s for 2 vCPU / 2 GiB) | [Pricing](https://e2b.dev/pricing); measured start to confirmed kill only |
| Exa Search & Contents | Search `$0.007`/req (<=10 results), `$0.001`/extra result, `$0.001`/summary; Contents `$0.001`/page/type | [Pricing](https://exa.ai/pricing); `costDollars.total` recorded as `provider_estimate` when finite nonnegative |
| Firecrawl | Configured `FIRECRAWL_CREDIT_COST_USD` (Hobby annual ref `$0.0032`/included credit) | [Pricing](https://www.firecrawl.dev/pricing); plan-specific configured rate |
| X API v2 | Posts `$0.005`/resource, users `$0.010`/resource, eligible owned reads `$0.001`/resource | [Pricing](https://docs.x.com/x-api/getting-started/pricing); configured account rates |
| Runware Seedream 5.0 Lite (retired) | `$0.035`/image | Historical catalog entry retained for past rows only |

## Observation and maintenance

- Model responses, audio synthesis chunks, transcription chunks, and generated
  images are recorded in independent short accounting transactions before
  downstream validation, decoding, stitching, storage, or lease-fenced
  finalization can fail. Stable response/attempt identities make duplicate
  observation idempotent.
- `cost_basis` distinguishes `provider_reported`, `provider_estimate`,
  `public_list_estimate`, `configured_rate`, and `non_billable`.
- Self-hosted `document_extractor` rows are recorded as `$0` (`non_billable`)
  for external vendor spend; host compute, storage, bandwidth, and fixed plan
  fees are reconciled separately against invoices.
- Observers cannot reconstruct charges lost to request timeouts or process
  crashes before DB persistence; reconcile monthly against vendor portals.
- To update a rate, add a dated forward migration with an official source URL;
  never rewrite historical catalog rows or historical charges.
