# Local Development and Self-Hosting

This guide covers running Newsbuddy locally with native PostgreSQL or Docker Compose, configuring environment variables, building the iOS client, using the `newsbuddy` CLI, and verifying changes. For low-level runtime internals and operator commands, see [`docs/library/operations/environment.md`](../operations/environment.md) and [`docs/library/operations/command-index.md`](../operations/command-index.md).

## Prerequisites

- **Rust 1.94.1** and Cargo
- **PostgreSQL 15+** (the macOS helper installs Homebrew PostgreSQL if needed)
- **uv** only for the isolated Crawl4AI extractor and offline eval package
- **Docker Compose** only for containerized development or production-style runs

## Native PostgreSQL quick start

Running services directly on the host against local PostgreSQL is the default development path.

```bash
git clone https://github.com/willemave/newsbuddy.git
cd newsbuddy

# Install/start PostgreSQL, create the local app DB/user, and update .env
./scripts/setup_local_postgres.sh

# Start the full local stack
./scripts/start_services.sh all --env-file .env

# Or use bounded pools on an explicit, unoccupied port for local E2E runs
./scripts/start_services.sh all --env-file .env --local-e2e --port 8010
```

`setup_local_postgres.sh` creates the `newsly` database and role and points `DATABASE_URL` in `.env` at `127.0.0.1:5432`.

## Local start scripts

Run individual services with `./scripts/start_services.sh`:

```bash
./scripts/start_services.sh all --env-file .env
./scripts/start_services.sh server --env-file .env --port 8000
./scripts/start_services.sh workers --env-file .env
./scripts/start_services.sh scheduler --env-file .env
./scripts/start_services.sh extractor --env-file .env
./scripts/start_services.sh migrate --env-file .env
```

When running the `--local-e2e` profile on a non-default port, pass the same origin to the iOS helper:

```bash
./scripts/codex_run_ios.sh --api-base-url http://127.0.0.1:8010
```

## Docker quick start

Use Docker Compose for containerized or production-style runs (not required for day-to-day local work):

```bash
git clone https://github.com/willemave/newsbuddy.git
cd newsbuddy

cp .env.example .env
# Edit .env with your provider keys and local secrets

docker compose up --build -d
docker compose logs -f api workers scheduler document-extractor bgutil-provider
```

Default exposed ports:

- API: `http://127.0.0.1:8000`
- PostgreSQL: `127.0.0.1:5432`

Production uses the separate blue-green topology in [`docker-compose.production.yml`](../../../docker-compose.production.yml) and [`.github/workflows/docker-racknerd-deploy.yml`](../../../.github/workflows/docker-racknerd-deploy.yml).

## Environment variables

See [`.env.example`](../../../.env.example) for the complete non-secret template.

| Variable | Required | Description |
|----------|:--------:|-------------|
| `DATABASE_URL` | Yes | Native PostgreSQL URL used by SQLx (`127.0.0.1:5432` for local development) |
| `PORT` | | API bind port (default `8000`) |
| `JWT_SECRET_KEY` | Yes | Token-signing key |
| `ADMIN_PASSWORD` | Yes | Admin panel access |
| `DOCUMENT_EXTRACTOR_SHARED_SECRET` | Yes | Shared secret for the Rust-to-extractor boundary |
| `E2B_API_KEY` | | Agent sandbox control and command streaming |
| `OPENAI_API_KEY` | | Provider operations configured for OpenAI |
| `OPENROUTER_API_KEY` | | Provider operations configured for OpenRouter (Claude, embeddings, decisions, artwork) |
| `EXA_API_KEY` | | Web search in chat |

## iOS app

```bash
open client/newsly/newsly.xcodeproj
```

Build and run on a simulator or device. The app connects to `http://127.0.0.1:8000` by default and includes Apple Sign In, the Share Extension, integrated chat, Briefing audio, Learning Decks, and local Markdown export.

## CLI (`newsbuddy`)

Install from Homebrew or from source:

```bash
# Homebrew tap
brew install willemave/newsbuddy/newsbuddy
brew update && brew upgrade newsbuddy

# Or from this repository
cargo install --locked --path rust/crates/newsly-cli
```

Common commands (see [`rust/crates/newsly-cli/README.md`](../../../rust/crates/newsly-cli/README.md) for the full reference and upgrade notes):

```bash
newsbuddy auth login
newsbuddy sources add "https://simonwillison.net/atom/everything/" --feed-type atom --display-name "Simon Willison"
newsbuddy content submit "https://example.com/great-post" --wait
newsbuddy content list --read-filter unread --limit 20
newsbuddy news list --read-filter unread
newsbuddy news convert 4821
newsbuddy search "transformer architectures" --limit 10
newsbuddy library sync --dir ~/newsbuddy-library --include-source
newsbuddy sources list
```

## Project structure

```text
rust/
└── crates/             # Axum API, domain, SQLx, queue, workers, providers, E2B, CLI
python/
├── document_extractor/ # Database-free Crawl4AI extraction service
└── evals/              # Offline embedding and model evaluation pipelines
client/
└── newsly/             # SwiftUI iOS app + Share Extension
contracts/              # Versioned OpenAPI and ownership policy artifacts
docs/                   # Product & design principles, laws, architecture, guides
```

## Checks and Python islands

```bash
# Rust workspace checks
cd rust
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
cd ..

# Public contract drift and E2B template validation
scripts/check_public_contracts.sh
scripts/run_sqlx_migrations.sh
scripts/build_agent_vm_template.sh --check

# Isolated Python packages
uv sync --project python/document_extractor --frozen --group dev
uv run --project python/document_extractor pytest -q python/document_extractor/tests

uv sync --project python/evals --frozen --group dev
uv run --project python/evals mypy --config-file python/evals/pyproject.toml \
  python/evals/src python/evals/scripts python/evals/tests
uv run --project python/evals pytest -q python/evals/tests
```
