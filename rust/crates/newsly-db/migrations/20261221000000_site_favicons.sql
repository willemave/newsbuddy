-- Per-host cached site favicons (direct fetch -> Google fallback -> FLUX schnell emblem)
-- plus runtime ownership and public list price entry for `runware:100@1`.

CREATE TABLE site_favicons (
    host text PRIMARY KEY,
    status text NOT NULL CHECK (status IN ('ready', 'failed')),
    source text CHECK (source IN ('direct', 'google_fallback', 'generated')),
    asset_path text,
    content_hash text,
    has_dark_glyph boolean NOT NULL DEFAULT false,
    source_width integer,
    source_height integer,
    attempt_count integer NOT NULL DEFAULT 1,
    last_error text,
    fetched_at timestamptz,
    retry_after timestamptz,
    created_at timestamptz NOT NULL DEFAULT timezone('UTC', clock_timestamp()),
    updated_at timestamptz NOT NULL DEFAULT timezone('UTC', clock_timestamp()),
    CONSTRAINT ck_site_favicons_host_nonempty CHECK (btrim(host) <> '' AND length(host) <= 253),
    CONSTRAINT ck_site_favicons_status_shape CHECK (
        (
            status = 'ready'
            AND source IS NOT NULL
            AND asset_path IS NOT NULL
            AND content_hash IS NOT NULL
            AND fetched_at IS NOT NULL
        )
        OR (
            status = 'failed'
            AND retry_after IS NOT NULL
        )
    )
);

CREATE INDEX idx_site_favicons_retry_after
    ON site_favicons (retry_after)
    WHERE status = 'failed' AND retry_after IS NOT NULL;

INSERT INTO runtime_ownership (
    resource_kind,
    resource_key,
    active_owner,
    active_version,
    updated_by,
    reason
)
VALUES (
    'task_type',
    'resolve_site_favicon',
    'rust',
    1,
    'migration:20261221000000',
    'Resolve per-host site favicons with FLUX schnell fallback'
)
ON CONFLICT (resource_kind, resource_key) DO NOTHING;

INSERT INTO vendor_resource_price_rates (
    provider,
    model,
    unit,
    effective_at,
    rate_usd,
    source_url,
    pricing_version
)
VALUES (
    'runware',
    'runware:100@1',
    'image',
    transaction_timestamp(),
    0.001,
    'https://runware.ai/models/bfl-flux-1-schnell',
    'official-public-2026-12-21'
)
ON CONFLICT (provider, model, unit, effective_at) DO NOTHING;
