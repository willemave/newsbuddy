# Newsly Security & Threat Model

This document states what Newsly defends strictly, what it deliberately does not over-engineer, and known security gaps tracked for future work. Read this before adding defensive layers or deciding whether a tradeoff is acceptable.

## 1. System profile and trust boundaries

Newsly is a small personal/private news reading and learning service running on a single AlmaLinux host behind Cloudflare and Nginx:

- **Public ingress:** Cloudflare -> Nginx (`scripts/deploy/newsly-nginx.conf`) -> blue/green Rust API (`newsly-api-blue` / `newsly-api-green`).
- **Co-located private containers:** `newsly-postgres` (PostgreSQL 17), `newsly-workers` (23 Rust queue workers), `newsly-scheduler`, database-free `newsly-document-extractor` (Crawl4AI), and `newsly-bgutil-provider`.
- **Clients:** Native SwiftUI iOS app + Share Extension (`client/newsly/`), Rust CLI (`newsbuddy`), and server-rendered `/admin` UI.
- **External boundaries:** Untrusted third-party web pages, RSS/Atom feeds, PDFs, favicons, and media; external model/tool vendors (OpenAI, OpenRouter, ElevenLabs, E2B, Exa, Firecrawl, X API v2).

## 2. Threats we guard strictly

1. **SSRF and hostile external content ingestion (`C1`, `P13`, `P24`).**
   - Every user-submitted URL, RSS/Atom feed, redirect hop, favicon fetch, and Crawl4AI browser request is validated against public-network IP ranges with DNS-pinned dispatch (`public_http` in `newsly-providers`, `url_safety.py` in `python/document_extractor`).
   - All fetches enforce strict byte and time bounds (except accepted RSS/Atom documents, which stay deadline-bounded). Downloaded HTML/XML/images are parsed inertly in Rust; untrusted payloads never execute on the host.
   - `python/document_extractor` has zero database access and fails closed without `DOCUMENT_EXTRACTOR_SHARED_SECRET`.

2. **LLM prompt injection and untrusted code execution (`CH12–CH15`, `P14`, `P16–P19`).**
   - Untrusted article/feed text enters model context. Any bash or Python execution happens exclusively inside fresh, ephemeral, task-scoped E2B sandboxes built from the canonical Newsly template with default passwordless `sudo` stripped before model access.
   - Sandboxes start with no mounted user corpus, no Newsly callback token, and no vendor API keys. Knowledge stays authoritative on the host; only explicitly requested, reauthorized, bounded items are copied into the task workspace.
   - Learning Deck HTML validation enforces pinned external Reveal.js assets and rejects untrusted external script URLs (`learning_deck/artifacts.rs`).

3. **Per-user tenant isolation and account deletion (`A1`, `A4`, `C3`, `CH4`, `K1`, `P5`).**
   - Private product data (inbox, Knowledge, chats, Learning Decks, audio narrations, feeds, X connections, preferences) is strictly scoped to the authenticated user. Matching numeric IDs never grant cross-user access.
   - Account deletion requires fresh authorization, deactivates the account after durable cleanup acceptance, and scrubs all account-owned state, credentials, and CLI-link approvals.

4. **Authentication, tokens, and secret hygiene (`A2–A3`, `A5`, `A12`, `AV7`).**
   - Production authentication uses Apple Sign-In verified against Apple's identity token (binding client nonce when supplied, becoming mandatory after the installed-client migration window closes).
   - Refresh tokens rotate once with a short bounded replay window for the exact same rotation attempt (`A3`).
   - API keys are hashed and revocable (shown once on creation); X OAuth tokens and BYOK model keys are encrypted at rest (`token_cipher.rs`).
   - Secrets never enter logs, prompts, or error responses. Public API failures return stable error codes and request IDs without internal provider diagnostics or filesystem paths.
   - Live X app-bearer lookup uses `X_APP_BEARER_TOKEN` with `TWITTER_AUTH_TOKEN` as its active production fallback (`newsly-worker/src/config.rs`).

5. **External AI data-routing policy.**
   - **User-data OpenRouter calls** (embeddings, personal News filtering, category assignment, onboarding/search fast routing via `deepseek/deepseek-v4.1-flash-1214` on `fireworks/ultrafast` → `baseten/fast` → `modal/fast`, and agent runs via `openrouter.rs`) send `data_collection: "deny"`, `allow_fallbacks: false`, `require_parameters: true`, and `zdr: true` (`openrouter_provider_routing()` / `merge_openrouter_provider_routing()`).
   - **OpenRouter image generation** (`image_generation.rs`: `meta/muse-image-2` and `recraft/recraft-v4.1-flash-v2`) sends `data_collection: "deny"` without `zdr: true`, because those image models return HTTP 404 on ZDR-only routing. Note that artwork prompts include item summaries and key points, which can derive from privately submitted articles; treat this as an explicit, documented privacy tradeoff rather than assuming all artwork inputs are public.
   - External AI processing is disclosed in Settings alongside privacy/terms/support links (`A16`).

## 3. Explicit non-goals

Do not add architectural complexity, friction, or defensive ceremonies for threats outside Newsly's actual operating model:

- **No enterprise multi-tenant RBAC or org hierarchy.** Newsly is a small personal/private app, not a B2B SaaS platform. Per-user isolation (`A1`) is required; role matrices, org tenants, and audit-export frameworks are not.
- **No multi-region KMS or inter-container service mesh.** Containers share one AlmaLinux host behind Cloudflare and Nginx. Local loopback/bridge container networking and host-managed `.env.racknerd` are intentional.
- **Trusted host operator boundary.** SSH access (`news-app-server`), `newsly-admin`, and `/opt/news_app/.env.racknerd` belong to the trusted owner/operator.
- **Intentional dev-only debug login.** Local development and fixture evals rely on debug-user login gated behind an explicit non-production server flag (`A2`).
- **Intentional client caching and explicit public shares.** Signed-in local snapshots (`BriefingSnapshotStore`) and user-enabled public deck/audio share links (`AV1`, `K9`) are core product features, not data leaks.

## 4. Known security gaps (tracked for separate fixes)

These gaps were verified in code and should be addressed deliberately in scoped follow-up PRs rather than papered over in prose:

1. **Open Apple Sign-In registration (`rust/crates/newsly-api/src/apple_auth.rs`, `scripts/deploy/newsly-nginx.conf`):** Any valid Apple ID token for the app's bundle ID creates an active account. Per-user daily caps (configurable on `/admin/users`, defaulting to 10 Learning Decks, 10 Audio Episodes, 1,000 Chat turns, and 100 Transcription attempts per UTC day) bound paid-endpoint usage per account, while open registration itself has no invite allowlist or sign-in rate limit yet.
2. **Public `/admin` single-password login (`rust/crates/newsly-api/src/admin_auth.rs`, `rust/crates/newsly-api/src/config.rs`):** Layer 2 in-app hardening is active: `/auth/admin/login` applies bounded progressive cooldowns per client IP and globally (without hard lockouts) and logs every login attempt, default `admin_session` lifetime is 12 hours (`ADMIN_SESSION_EXPIRE_MINUTES=720`), and a shared same-origin middleware (`enforce_admin_origin`) blocks cross-origin and sibling-subdomain `POST` requests across all `/admin/*` and `/auth/admin/*` routes. Production `firewalld` restricts HTTP/HTTPS strictly to Cloudflare ranges. Layer 1 (Cloudflare Access zero-trust gate in front of `/admin*` and `/auth/admin*` on both `news.willemsavenue.com` and `racknerd-3b1b61d.willemsavenue.com`) adds edge identity enforcement in front of the password.
3. **E2B sandbox and chat-tool egress (`rust/crates/newsly-worker/src/task_sandbox/setup.rs`):** Sandbox networking blocks private IP ranges but allows public internet egress, and chat tools can both read user Knowledge and fetch arbitrary public URLs. Prompt instructions discourage unauthorized exfiltration, but are not a hard technical boundary against prompt injection.
4. **Hosted Learning Deck isolation (mitigated via opaque CSP sandbox + iOS WebView pinning):** Hosted deck HTML (`rust/crates/newsly-api/src/learning_decks/hosted.rs`) is served with `Content-Security-Policy: sandbox allow-scripts allow-popups allow-popups-to-escape-sandbox` (no `allow-same-origin`), `connect-src 'none'`, and `form-action 'none'`; all deck assets (including SVGs) carry `Content-Security-Policy: sandbox; default-src 'none'; style-src 'unsafe-inline'` plus credential-less `Access-Control-Allow-Origin: *` for fonts; and `LearningDeckWebView.swift` pins main-frame navigations to the deck's directory path. Serving decks from a dedicated origin remains an optional defense-in-depth improvement.
