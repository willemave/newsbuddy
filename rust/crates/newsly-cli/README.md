# `newsbuddy` Rust CLI

`newsbuddy` is the authenticated user CLI for the Newsly API. It manages
content, News, sources, search, onboarding, jobs, and a local Markdown library.
It is an HTTP client and never connects directly to PostgreSQL. Operational
health, ownership, usage, and repair commands belong to the separate
`newsly-admin` binary.

The Rust implementation uses the `newsbuddy` binary name and saved config
files, JSON/text output contract, QR login, and library manifest format.

## Install from source

From the repository root:

```bash
cargo install --locked --path rust/crates/newsly-cli
newsbuddy version
```

For development without installation:

```bash
cargo run --manifest-path rust/Cargo.toml \
  -p newsly-cli --bin newsbuddy -- version
```

Homebrew releases are maintained in the external `willemave/newsbuddy` tap:

```bash
brew install willemave/newsbuddy/newsbuddy
# Existing installations:
brew update
brew upgrade newsbuddy
```

Version 0.2.0 replaces the Go implementation with this Rust CLI. CLI releases
use `cli-v<version>` tags and a matching tap update; backend deployment does not
publish a CLI release.

### Upgrading to 0.3.0

- Use `NEWSBUDDY_CONFIG`, `NEWSBUDDY_SERVER`, and `NEWSBUDDY_API_KEY` for environment
  overrides. `NEWSBUDDY_CONFIG_PATH` and the legacy `NEWSLY_AGENT_*` aliases are
  no longer read. Existing config files keep their format and default location.
- Remove `--content-type` from `content submit` and `content summarize`; the
  server determines the content type.
- Remove the redundant `--wait` flag from `jobs wait`; that command always waits.
  `--wait-interval` and `--wait-timeout` remain supported.
- Argument errors now print a usage error on stderr and exit with status 2
  (previously 1), without a JSON error envelope on stdout. This includes invalid
  limits, durations, output formats, feed types, and unknown flags. Help prints
  to stdout and exits 0. Accepted feed types remain `atom`, `substack`, and
  `podcast_rss`.
- Library sync reads `.newsbuddy-manifest.json` only. If an older library has
  only `.newsly-agent-manifest.json`, rename it to `.newsbuddy-manifest.json`
  before syncing to preserve tracking of its downloaded files. Keep an existing
  `.newsbuddy-manifest.json` when both files are present.

This release also preserves structured server error messages for missing
resources and validates job wait intervals before making a request.

## Get the last ten favorited articles

```bash
newsbuddy content favorites --limit 10
newsbuddy content favorites --limit 10 --output text
```

Favorites are articles saved to Knowledge. Results follow the user's save time,
newest first, rather than publication or ingestion time. The command follows
Knowledge pages in batches of 100 and skips podcasts and other content types until it finds ten
articles or exhausts the library. The default limit is 10; valid limits are 1–100.
The whole lookup shares the `--timeout` deadline. Failures do not return a
successful partial list.

Use `rust/target/debug/newsbuddy` when testing a local build. An older installed
Homebrew binary does not gain this command until it is updated.

## Configuration and login

The default config file is:

```text
~/.config/newsbuddy/config.json
```

It contains `server_url`, `api_key`, and `library_root`. Resolution precedence
is command-line flag, environment variable, config file, then the default
library path. The default library path is
`~/.local/share/newsbuddy/library`. Config files and downloaded library files
are written with owner-only permissions.

Set the server and link the CLI to the iOS app:

```bash
newsbuddy config set server https://news.example.com
newsbuddy auth login
newsbuddy config show
```

`auth login` starts an unauthenticated link session, prints a QR code and
approval URL to stderr, waits for app approval, and stores the returned API key.
The following overrides remain supported:

- config path: `--config` or `NEWSBUDDY_CONFIG`;
- server: `--server` or `NEWSBUDDY_SERVER`;
- API key: `--api-key` or `NEWSBUDDY_API_KEY`;
- output: `--output json|text`, with `--json` as the JSON shortcut;
- HTTP deadline: `--timeout`, which defaults to `30s`.

## Local API keys over HTTP

The existing admin HTTP API can create a key without an iOS approval:

1. Start the API with `scripts/start_services.sh server --env-file .env --port 8000`.
2. `POST /auth/admin/login` with JSON `{"password":"<local ADMIN_PASSWORD>"}`.
   Retain the returned `admin_session` cookie.
3. `GET /admin/api-keys` with that cookie to list target users.
4. `POST /admin/api-keys/create` with the cookie and form body `user_id=<id>`
   (`application/x-www-form-urlencoded`). The HTML response reveals the new key
   once in the **New Key** block. Select the user whose library you intend to read.
5. Pass the key as `NEWSBUDDY_API_KEY` or in a dedicated owner-only config file.
   `POST /admin/api-keys/<key-id>/revoke` revokes it when the test is finished.

These are authenticated admin endpoints, not an anonymous token-generation
route. The browser equivalent is <http://127.0.0.1:8000/admin/api-keys>.
Do not put raw keys or admin cookies in test reports. A local key only grants
access to the selected local account; an empty fixture account does not contain
the user's production favorites.

For an interactive test in zsh, paste the key at a hidden prompt:

```zsh
read -rs 'NEWSBUDDY_API_KEY?Local API key: '
export NEWSBUDDY_API_KEY
rust/target/debug/newsbuddy --server http://127.0.0.1:8000 content favorites
unset NEWSBUDDY_API_KEY
```

## Commands

```bash
# Content and submission status
newsbuddy content list --read-filter unread --limit 25
newsbuddy content get 42
newsbuddy content submit https://example.com/article --wait
newsbuddy content summarize https://example.com/article --wait
newsbuddy content submissions list --limit 25

# Short-form News
newsbuddy news list --read-filter unread
newsbuddy news get 4821
newsbuddy news convert 4821
newsbuddy news mark-read 4821 4822

# Sources and provider-backed search
newsbuddy sources list --type atom
newsbuddy sources add https://example.com/feed.xml --feed-type atom
newsbuddy search "transformer architectures" --limit 10 --include-podcasts

# Onboarding and jobs
newsbuddy onboarding start --brief "Rust and database systems" --wait
newsbuddy onboarding status 17
newsbuddy onboarding complete 17 --accept-all
newsbuddy jobs get 1201
newsbuddy jobs wait 1201

# Local Markdown library
newsbuddy config set library-root ~/newsbuddy-library
newsbuddy library sync --include-source

# Shell integration
newsbuddy completion zsh
newsbuddy version
```

Supported source types are `atom`, `substack`, and `podcast_rss`. Submit and
onboarding wait operations accept `--wait-interval` and `--wait-timeout`.
`content summarize` uses the same submission route as `content submit` and also
saves the result to Knowledge and marks it read.

## Output contract

Pretty JSON is the default. Successful operations use a stable envelope:

```json
{
  "command": "content.submit",
  "ok": true,
  "data": {
    "content_id": 42,
    "task_id": 1201
  }
}
```

Waited operations may add a `job` field. Failures use `ok: false`, the config
path, and the canonical API error fields when the server supplied them:

```json
{
  "command": "sources.add",
  "ok": false,
  "error": {
    "message": "already subscribed",
    "status_code": 409,
    "code": "already_exists",
    "details": {},
    "retryable": false,
    "request_id": "request-id"
  },
  "config_path": "/Users/example/.config/newsbuddy/config.json"
}
```

`--output text` keeps the same command, status, data, job, and error content in
a terminal-oriented layout. Operational and API failures exit with status 1.

## Library sync safety

`library sync` treats the remote manifest as desired state while deleting only
files tracked by the previous local manifest. It verifies SHA-256 before
publication, repairs missing or corrupt files, writes files atomically, rejects
paths outside the root and writes through symlinks, and refuses to prune every
tracked file from an empty remote manifest unless `--allow-prune-all` is set.
Before downloading, it checks both inventories for canonical lowercase ASCII paths,
duplicate remote entries, file/directory conflicts, symlinks and nonregular targets.
The local manifest `.newsbuddy-manifest.json` is reserved for sync metadata.

## Development

From the repository root:

```bash
cargo fmt --manifest-path rust/Cargo.toml --all -- --check
cargo clippy --manifest-path rust/Cargo.toml \
  -p newsly-cli --all-targets -- -D warnings
cargo test --manifest-path rust/Cargo.toml -p newsly-cli
```

The CLI imports outbound request and error contracts from `newsly-contracts`.
Ordinary successful response bodies remain `serde_json::Value` at the transport
boundary so a newly added server enum value does not break an older CLI.
