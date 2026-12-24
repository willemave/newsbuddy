-- Add official public list pricing for OpenAI GPT-6.2 Sol, GPT-6.3 Astra, and ElevenLabs v4 TTS,
-- and update News filter admission/settlement SQL functions for TypeSafe Jev 1.16.

INSERT INTO vendor_token_price_rates
    (provider, model, effective_at, input_per_million_usd,
     cached_input_per_million_usd, cache_write_per_million_usd,
     output_per_million_usd, fast_multiplier, batch_multiplier, flex_multiplier,
     long_context_threshold, long_input_per_million_usd,
     long_cached_input_per_million_usd, long_cache_write_per_million_usd,
     long_output_per_million_usd, source_url, pricing_version)
VALUES
    ('openai', 'gpt-6.2-sol', transaction_timestamp(), 2.00, 0.10, 2.50, 10.00,
     2.0, 0.5, NULL,
     272000, 4.00, 0.20, 5.00, 15.00,
     'https://developers.openai.com/api/docs/models/gpt-6.2-sol', 'openai-standard-2026-12-23'),
    ('openai', 'gpt-6.3-astra', transaction_timestamp(), 8.00, 0.40, 10.00, 40.00,
     2.0, 0.5, NULL,
     272000, 16.00, 0.80, 20.00, 60.00,
     'https://developers.openai.com/api/docs/models/gpt-6.3-astra', 'openai-standard-2026-12-23');

INSERT INTO vendor_resource_price_rates
    (provider, model, unit, effective_at, rate_usd, source_url, pricing_version)
SELECT provider, model, unit, transaction_timestamp(), rate_usd, source_url,
       'official-public-2026-12-23'
FROM (VALUES
    ('elevenlabs', 'eleven_v4_turbo', 'character', 0.00004, 'https://elevenlabs.io/pricing/api'),
    ('elevenlabs', 'eleven_v4', 'character', 0.00008, 'https://elevenlabs.io/pricing/api')
) AS rates(provider, model, unit, rate_usd, source_url);

CREATE OR REPLACE FUNCTION news_filter_admits(p_user bigint,p_news bigint,p_unavailable boolean DEFAULT false)
RETURNS boolean LANGUAGE sql STABLE AS $$
    SELECT CASE
      WHEN NOT COALESCE(pref.enabled,false) THEN true
      WHEN EXISTS(SELECT 1 FROM briefing_segments s WHERE s.user_id=p_user
          AND s.status IN ('active','degraded') AND s.source_keys::jsonb ? ('news:' || n.id::text)) THEN true
      WHEN COALESCE(n.published_at,n.ingested_at) < timezone('UTC',now())-interval '7 days' THEN false
      ELSE COALESCE((SELECT NOT(d.choice='no_match' AND d.no_match_probability>=0.90) FROM news_filter_decisions d
          WHERE d.user_id=p_user AND d.news_item_id=n.id AND d.revision=pref.revision
            AND d.input_hash=news_filter_input_hash(n) AND d.evaluator_version='jev-1.16-20261216-prose-choice-v1-p90'
            ),COALESCE(p_unavailable,false)) END
    FROM news_items n LEFT JOIN LATERAL (SELECT revision,enabled FROM news_filter_preferences
         WHERE user_id=p_user ORDER BY revision DESC LIMIT 1) pref ON true
    WHERE n.id=p_news
$$;

CREATE OR REPLACE FUNCTION news_filter_settled(p_user bigint,p_news bigint) RETURNS boolean LANGUAGE sql STABLE AS $$
    SELECT COALESCE(pref.enabled,false) AND (
        COALESCE(n.published_at,n.ingested_at)<timezone('UTC',now())-interval '7 days'
        OR EXISTS(SELECT 1 FROM news_filter_decisions d WHERE d.user_id=p_user AND d.news_item_id=n.id
          AND d.revision=pref.revision AND d.input_hash=news_filter_input_hash(n)
          AND d.evaluator_version='jev-1.16-20261216-prose-choice-v1-p90' AND d.choice='no_match' AND d.no_match_probability>=0.90)
        OR (NOT EXISTS(SELECT 1 FROM news_filter_decisions d WHERE d.user_id=p_user AND d.news_item_id=n.id
          AND d.revision=pref.revision AND d.input_hash=news_filter_input_hash(n)
          AND d.evaluator_version='jev-1.16-20261216-prose-choice-v1-p90')
          AND EXISTS(SELECT 1 FROM news_filter_daily_usage u WHERE u.user_id=p_user AND u.day=(now() AT TIME ZONE 'UTC')::date AND u.background_count>=500))
    ) FROM news_items n LEFT JOIN LATERAL (SELECT revision,enabled FROM news_filter_preferences
        WHERE user_id=p_user ORDER BY revision DESC LIMIT 1) pref ON true WHERE n.id=p_news
$$;
