-- Image generation operations record provider-reported charges directly from
-- OpenRouter `/api/v1/images/generations` (`usage.cost`). Skip token-rate
-- pricing so unpriced image rows retain their explicit `missing_provider_cost`
-- reason instead of being overwritten or mispriced by a token catalog row.
CREATE OR REPLACE FUNCTION price_vendor_token_usage() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    normalized_model text;
    price vendor_token_price_rates%ROWTYPE;
    read_tokens bigint;
    write_tokens bigint;
    reason text;
    input_rate numeric;
    read_rate numeric;
    write_rate numeric;
    output_rate numeric;
    tier text;
    tier_multiplier numeric := 1;
BEGIN
    IF NEW.cost_usd IS NOT NULL THEN
        -- Never turn a caller's estimate into a provider-reported charge by provider name.
        IF NEW.cost_basis IS NULL THEN
            NEW.cost_basis := CASE NEW.provider
                WHEN 'firecrawl' THEN 'configured_rate'
                WHEN 'x' THEN 'configured_rate'
                ELSE 'unclassified'
            END;
        END IF;
        RETURN NEW;
    END IF;
    IF NEW.provider NOT IN ('openai', 'openrouter')
       OR NEW.operation = 'transcription.openai'
       OR NEW.operation LIKE 'image_generation.%' THEN
        RETURN NEW;
    END IF;
    NEW.pricing_version := NULL;
    NEW.cost_basis := NULL;
    read_tokens := COALESCE(NEW.cache_read_tokens, 0);
    write_tokens := COALESCE(NEW.cache_write_tokens, 0);
    IF NEW.request_count IS DISTINCT FROM 1 THEN
        reason := 'aggregate_or_unobserved_requests';
    ELSIF NEW.metadata::jsonb ->> 'usage_is_observed' = 'false' THEN
        reason := 'missing_provider_usage';
    ELSIF NEW.input_tokens IS NULL OR NEW.output_tokens IS NULL
          OR NEW.input_tokens <= 0 OR NEW.output_tokens < 0 THEN
        reason := 'missing_or_invalid_token_usage';
    ELSIF read_tokens < 0 OR write_tokens < 0 OR read_tokens + write_tokens > NEW.input_tokens THEN
        reason := 'invalid_cache_token_usage';
    END IF;
    IF NEW.provider = 'openai' THEN
        normalized_model := CASE WHEN NEW.model LIKE 'openai:%'
            THEN substring(NEW.model FROM 8) ELSE NEW.model END;
        IF reason IS NULL THEN
            IF NEW.metadata::jsonb ? 'model_request_sequence' THEN
                -- Per-response observations report the owned endpoint and returned tier.
                IF NEW.metadata::jsonb ->> 'endpoint' IS DISTINCT FROM 'https://api.openai.com/v1/responses'
                   OR COALESCE(NEW.metadata::jsonb ->> 'service_tier', '') NOT IN ('standard','default','fast','priority','batch','flex') THEN
                    reason := 'unverified_endpoint_or_service_tier';
                END IF;
            ELSIF NOT (NEW.operation LIKE 'news_processing.%'
                OR NEW.operation LIKE 'news_discussions.%'
                OR NEW.operation LIKE 'summarization.%'
                OR NEW.operation = 'briefing.compose_window.observed'
                OR NEW.operation = 'content_analyzer.analyze_url')
                OR COALESCE(NEW.metadata::jsonb ->> 'service_tier', 'standard') NOT IN ('standard','default') THEN
                reason := 'unverified_operation_or_service_tier';
            END IF;
        END IF;
    ELSE
        normalized_model := lower(CASE WHEN NEW.model LIKE 'openrouter:%'
            THEN substring(NEW.model FROM 12) ELSE NEW.model END);
    END IF;
    IF reason IS NULL THEN
        SELECT * INTO price FROM vendor_token_price_rates AS rate
        WHERE rate.provider = NEW.provider AND rate.model = normalized_model
          AND rate.effective_at <= NEW.created_at AT TIME ZONE 'UTC'
        ORDER BY rate.effective_at DESC LIMIT 1;
        IF NOT FOUND THEN
            reason := 'missing_applicable_model_rate';
        END IF;
    END IF;
    IF reason IS NULL THEN
        input_rate := price.input_per_million_usd;
        read_rate := price.cached_input_per_million_usd;
        write_rate := price.cache_write_per_million_usd;
        output_rate := price.output_per_million_usd;
        IF NEW.provider = 'openai' AND NEW.input_tokens > COALESCE(price.long_context_threshold, 272000) THEN
            IF price.long_context_threshold IS NULL THEN
                reason := 'missing_long_context_rate';
            ELSE
                input_rate := price.long_input_per_million_usd;
                read_rate := price.long_cached_input_per_million_usd;
                write_rate := price.long_cache_write_per_million_usd;
                output_rate := price.long_output_per_million_usd;
            END IF;
        END IF;
    END IF;
    IF reason IS NULL AND NEW.provider = 'openai' THEN
        tier := COALESCE(NEW.metadata::jsonb ->> 'service_tier', 'standard');
        tier_multiplier := CASE tier
            WHEN 'standard' THEN 1 WHEN 'default' THEN 1
            WHEN 'fast' THEN price.fast_multiplier WHEN 'priority' THEN price.fast_multiplier
            WHEN 'batch' THEN price.batch_multiplier WHEN 'flex' THEN price.flex_multiplier
            ELSE NULL END;
        IF tier_multiplier IS NULL THEN
            reason := 'missing_service_tier_rate';
        ELSE
            input_rate := input_rate * tier_multiplier;
            read_rate := read_rate * tier_multiplier;
            write_rate := write_rate * tier_multiplier;
            output_rate := output_rate * tier_multiplier;
        END IF;
    END IF;
    IF reason IS NOT NULL THEN
        NEW.metadata := (COALESCE(NEW.metadata::jsonb, '{}'::jsonb)
            || jsonb_build_object('cost_reason', reason))::json;
        RETURN NEW;
    END IF;
    NEW.cost_usd := ((NEW.input_tokens - read_tokens - write_tokens) * input_rate
        + read_tokens * read_rate + write_tokens * write_rate + NEW.output_tokens * output_rate)::double precision / 1000000.0;
    NEW.pricing_version := price.pricing_version;
    NEW.cost_basis := 'public_list_estimate';
    NEW.metadata := (COALESCE(NEW.metadata::jsonb, '{}'::jsonb) - 'cost_reason'
        || jsonb_build_object('pricing', jsonb_build_object(
            'basis', 'public_list_estimate', 'source_url', price.source_url,
            'version', price.pricing_version, 'effective_at', price.effective_at,
            'unit', 'million_tokens', 'service_tier', tier, 'tier_multiplier', tier_multiplier,
            'input_rate_usd', input_rate,
            'cache_read_rate_usd', read_rate, 'cache_write_rate_usd', write_rate,
            'output_rate_usd', output_rate)))::json;
    RETURN NEW;
END;
$$;
