# Newsly evals

This is a local Python package for constructing model-evaluation datasets,
running model evaluations, and reporting results. It does not import the Newsly
backend, claim queue work, or own production matching policy.

The [chat eval harness](CHAT_EVALS.md) generates synthetic initial state from YAML
as SQL, bootstraps a disposable local database, and exercises Rust through HTTP.
This fixture-only PostgreSQL access is separate from production-data exports.

Every durable dataset produced here is a versioned JSON or JSONL artifact. Any
snapshot of Newsly rows must be exported read-only by Rust/operator tooling
before Python sees it. `python/evals/scripts/export_title_clustering_dataset.py` normalizes
that snapshot and records source/output SHA-256 digests; it never accepts a
database URL.

The relation workflow is deliberately two phase:

1. `newsly-eval-driver prepare-relations` asks the production Rust policy for
   every canonical string and SHA-256 required by a case set.
2. Python encodes those strings and creates a versioned embedding bundle.
3. `newsly-eval-driver score-relations` executes production Rust clustering and
   returns decision traces and pairwise metrics.

Use `NEWSLY_EVAL_DRIVER` to point at an already-built driver binary. Otherwise
the package invokes the workspace binary through Cargo.

```bash
uv run --project python/evals newsly-evals relations \
  --cases relation-cases.json \
  --model sentence-transformers/all-MiniLM-L6-v2 \
  --output results.json
```

Prepare title-only judge batches without installing a judge SDK:

```bash
uv run --project python/evals python python/evals/scripts/run_title_clustering_opus.py \
  --input-jsonl outputs/title_clustering/content_rows_last_10000.jsonl \
  --prepare-only
```

Use the `local`, `hosted`, or `judge` extras only for the model pipeline being
evaluated. Provider calls and judge outputs are offline experiment artifacts;
they never persist application state.

The package is intentionally absent from production images.

## Cached-vector news category replay

`prepare_news_lens_replay.py` accepts a bounded public-news export from the Rust
operator, checks the encoder-v1 input hash and cached vector dimensions, and
creates versioned inputs for the Rust `replay-news-lenses` command. Python never
connects to the source database. The preparation script defines the dates and
cohorts of the September 2026 experiment; adjust those explicitly for a new study.

```bash
PYTHONPATH=python/evals/src uv run --project python/evals python \
  python/evals/scripts/prepare_news_lens_replay.py \
  --operator-export test-results/news-lens-replay-20260927/production-sample.operator-json \
  --output-dir test-results/news-lens-replay-20260927 \
  --cohort all --cadence weekly
cargo run --release --manifest-path rust/Cargo.toml -p newsly-eval-driver -- \
  replay-news-lenses \
  --input test-results/news-lens-replay-20260927/all-weekly.input.json \
  --output test-results/news-lens-replay-20260927/all-weekly.output.json
uv run --project python/evals python python/evals/scripts/summarize_news_lens_replay.py \
  --directory test-results/news-lens-replay-20260927
```

Repeat with `--cohort technology` or `general`, and `--cadence nightly
--compact-matrix`. The Rust driver owns the experimental clustering algorithms;
these are geometric counterfactuals, not production routing policy. In particular,
`incremental_surrogate` is not an exact production baseline. Current backfilled
vectors do not reconstruct historical deployed state. Raw samples and outputs
stay under ignored `test-results/`; check in the aggregate report and method only.

The workflow makes no embedding, category-naming, or model-judge calls. See the
[September replay report](../../docs/initiatives/2026-09-27-news-category-replay-results.md)
for the sample provenance, limitations, and results.

Run the isolated static and behavioral checks from the repository root:

```bash
uv run --project python/evals ruff check \
  python/evals/src python/evals/scripts python/evals/tests
uv run --project python/evals mypy --config-file python/evals/pyproject.toml \
  python/evals/src python/evals/scripts python/evals/tests
uv run --project python/evals pytest -q python/evals/tests
```

## News preference filtering

The [filter ablation harness](FILTER_EVALS.md) freezes public-news summary/profile pairs,
compares four filter text structures with Jev, and collects blinded local Opus reference labels.
Its durable attempt budgets, repeat audit and development-only selection are offline artifacts;
no production filtering policy is implemented by this package.


### Rust adapter canaries and archived comparisons

The manual examples in `rust/crates/newsly-providers/examples/` exercise the
shipping Rust gateway rather than a second production implementation:

- `briefing_compose_canary.rs`: one captured composition request.
- `briefing_membership_canary.rs`: two captured category-membership requests.
- `news_category_canary.rs`: three frozen public-evidence category requests.
- `news_category_evaluation.rs`: resumable evaluation of the 120 frozen held-out
  stories through `NewsCategoryGateway`. The Python category runner owns the
  earlier comparison artifacts; this example verifies the Rust adapter against
  those same inputs.

These are opt-in paid tools, not local test-gate commands. Consult each example's
argument validation and obtain authorization for its provider budget before a new
run. Preserve existing checkpoints and source snapshots.

The historical embedding comparator is described in
[`2026-10-18-jev-versus-embedding-routing.md`](../../docs/initiatives/2026-10-18-jev-versus-embedding-routing.md).
[`reports/Low cost Newsly filtering.md`](../../reports/Low%20cost%20Newsly%20filtering.md)
and its [`research_notes` archive](../../research_notes/Low%20cost%20Newsly%20filtering/)
retain the original research and independent-review evidence; they are not loaded
by either Python package or the application runtime.

## Onboarding discovery and News scoring

Run from `python/evals`. The paid smoke test sends 72 discovery requests (12 prompts × three trials × two versions) to two separate loopback API and worker stacks. Use isolated disposable databases and test users, with `NEWSLY_BASELINE_TOKEN` and `NEWSLY_CANDIDATE_TOKEN` set to the respective bearer tokens. Keep the provider configuration matched. Each run persists suggestions. The client never confirms subscriptions. A transport error stops the run without retrying a possibly accepted request. Check the server before repeating a partial run. The output file must be new.

```sh
uv run python -m newsly_evals.onboarding live --baseline http://127.0.0.1:8001 --candidate http://127.0.0.1:8002 --output /tmp/discovery.jsonl
uv run python -m newsly_evals.onboarding score /tmp/discovery.jsonl
```

The live command records server-validated feeds, other source counts and time from submission to the observed terminal status, including polling. It alternates version order. Score preserves failures as incomplete discoveries and rejects missing trials, repeated run IDs within a version, and mismatched prompts.

Review a copy of the JSONL before measuring relevance. Label each feed's `topics` using exact labels in `prompt.topics`. Use an empty list for irrelevant sources and null for unreviewed ones. The audio-only case requires podcasts and excludes written feeds and subreddits. Optional fields come from matched worker or client evidence. Use the same validation stage on both arms. For the publication pool, set `proposed` to `candidates` and `validated` to the pre-deduplication `validated` count from the same `onboarding feed pool` event. The later selector's `proposed` counts ranked suggestions and has a different denominator. When comparing with a baseline that validates only after selection, leave these two fields unset unless you have comparable counts. Set `retries` to retry count, `cost_usd` to total spend, and `first_list_ms` and `first_topic_ms` to elapsed times from onboarding completion. The API alone does not expose these.

For a matched News replay add a `news` object to each result. Use the same human-labeled story IDs for each pair. Put stories with no recurring topic in `misc`.

```json
{"expected":{"1":"art","2":"art","3":"misc"},"groups":{"Museums":["1","2"],"misc":["3"]}}
```

Precision and recall compare story pairs placed together, ignoring title wording and excluding pairs within Briefs. Missing stories, duplicate assignments and the Briefs share are separate measures. A metric contributes only where both versions have all three observations. The report gives counts, candidate minus baseline, relative change when defined and a 95% paired bootstrap interval resampling prompts (2,000 draws, omitted for one prompt). Treat this small suite as a smoke test.
