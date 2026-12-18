-- Roll-forward migration introducing two-step News story groups + prose roundups overlay.
-- 1. `briefing_segments` remains the single canonical coverage authority across all tiers,
--    gaining `segment_kind` ('card' for Articles/Podcasts, 'story_group' for News clusters,
--    'legacy_prose' for retired historical News prose segments).
-- 2. `briefing_news_roundups` holds optional LLM-composed News prose roundups referencing
--    the durable `story_group` segment IDs they cover (no separate coverage authority).
-- 3. `users.reading_experience` defaults to 'stories' (normal clustered News list) while
--    'briefing' selects the composed News prose view.

-- Acquire user and Briefing state locks first to match live lock ordering
-- (`users` -> `briefing_states` -> `briefing_lenses` -> `briefing_segments` -> `briefing_news_roundups`).
DO $$
BEGIN
    PERFORM id FROM users ORDER BY id FOR UPDATE;
    PERFORM user_id FROM briefing_states ORDER BY user_id FOR UPDATE;
END $$;

ALTER TABLE briefing_segments
    ADD COLUMN segment_kind text NOT NULL DEFAULT 'card'
    CHECK (segment_kind IN ('card', 'story_group', 'legacy_prose'));

CREATE TABLE briefing_news_roundups (
    id bigserial PRIMARY KEY,
    lens_id integer NOT NULL,
    user_id integer NOT NULL,
    story_segment_ids bigint[] NOT NULL,
    blocks jsonb NOT NULL,
    markdown_raw text NOT NULL,
    narration_text text NOT NULL,
    source_keys jsonb NOT NULL,
    event_groups jsonb,
    status character varying(16) NOT NULL
        CHECK (status IN ('active', 'degraded', 'compacted', 'retired')),
    model character varying(64) NOT NULL,
    prompt_version text NOT NULL,
    input_tokens integer,
    output_tokens integer,
    generation_ms integer,
    warnings jsonb NOT NULL DEFAULT '[]'::jsonb,
    created_at timestamp without time zone DEFAULT timezone('UTC', now()) NOT NULL,
    updated_at timestamp without time zone DEFAULT timezone('UTC', now()) NOT NULL
);

CREATE INDEX idx_briefing_segments_lens_kind_status_created
    ON briefing_segments (lens_id, segment_kind, status, created_at DESC, id DESC);

CREATE INDEX idx_briefing_news_roundups_lens_status_created
    ON briefing_news_roundups (lens_id, status, created_at DESC, id DESC);

CREATE INDEX idx_briefing_news_roundups_user_status_created
    ON briefing_news_roundups (user_id, status, created_at DESC, id DESC);

CREATE INDEX idx_briefing_news_roundups_story_segment_ids
    ON briefing_news_roundups USING gin (story_segment_ids);

CREATE INDEX idx_news_items_representative_ready
    ON news_items (representative_news_item_id, ingested_at DESC, id DESC)
    WHERE representative_news_item_id IS NOT NULL AND status = 'ready';

-- Tag all pre-existing News segments as legacy_prose before backfilling active ones.
UPDATE briefing_segments AS segment
SET segment_kind = 'legacy_prose'
FROM briefing_lenses AS lens
WHERE lens.id = segment.lens_id
  AND lens.tier = 'news';

-- Backfill every active/degraded News prose segment into:
--   (a) one `story_group` row per event group in `briefing_segments`
--   (b) one matching prose roundup row in `briefing_news_roundups` linked to those story_segment_ids
-- and mark the legacy News prose segment `compacted` (including any empty-key orphans).
DO $$
DECLARE
    rec RECORD;
    grp jsonb;
    new_seg_id bigint;
    story_ids bigint[];
    group_narration text;
    grp_array jsonb;
BEGIN

    FOR rec IN
        SELECT segment.id, segment.lens_id, segment.user_id, segment.blocks,
               segment.markdown_raw, segment.narration_text, segment.source_keys,
               segment.event_groups, segment.status, segment.model,
               segment.prompt_version, segment.input_tokens, segment.output_tokens,
               segment.generation_ms, segment.warnings, segment.created_at,
               segment.updated_at
        FROM briefing_segments AS segment
        JOIN briefing_lenses AS lens ON lens.id = segment.lens_id
        WHERE lens.tier = 'news'
          AND segment.segment_kind = 'legacy_prose'
          AND segment.status IN ('active', 'degraded')
        ORDER BY segment.user_id, segment.created_at, segment.id
    LOOP
        story_ids := ARRAY[]::bigint[];

        IF rec.event_groups IS NOT NULL
           AND jsonb_typeof(rec.event_groups::jsonb) = 'array'
           AND jsonb_array_length(rec.event_groups::jsonb) > 0
        THEN
            grp_array := rec.event_groups::jsonb;
        ELSE
            SELECT COALESCE(jsonb_agg(jsonb_build_array(k)), '[]'::jsonb)
            INTO grp_array
            FROM jsonb_array_elements_text(
                CASE WHEN jsonb_typeof(rec.source_keys::jsonb) = 'array'
                     THEN rec.source_keys::jsonb ELSE '[]'::jsonb END
            ) AS k;
        END IF;

        FOR grp IN
            SELECT value FROM jsonb_array_elements(grp_array)
            WHERE jsonb_typeof(value) = 'array' AND jsonb_array_length(value) > 0
        LOOP
            SELECT COALESCE(
                NULLIF(string_agg(
                    COALESCE(
                        NULLIF(btrim(n.raw_metadata::jsonb #>> '{summary,title}'), ''),
                        NULLIF(btrim(n.raw_metadata::jsonb #>> '{article,title}'), ''),
                        left(btrim(n.summary_text), 120)
                    ),
                    '. '
                ), ''),
                NULLIF(btrim(rec.narration_text), ''),
                'News story'
            )
            INTO group_narration
            FROM jsonb_array_elements_text(grp) AS src(key)
            LEFT JOIN news_items AS n
              ON src.key LIKE 'news:%'
             AND substring(src.key FROM 6) ~ '^[0-9]+$'
             AND n.id = substring(src.key FROM 6)::bigint;

            INSERT INTO briefing_segments (
                lens_id, user_id, segment_kind, blocks, markdown_raw, narration_text,
                source_keys, event_groups, status, model, prompt_version, warnings,
                created_at, updated_at
            )
            VALUES (
                rec.lens_id, rec.user_id, 'story_group', '[]'::jsonb, '', group_narration,
                grp, jsonb_build_array(grp), 'active', 'deterministic', 'story-group-v1',
                '[]'::jsonb, rec.created_at, timezone('UTC', clock_timestamp())
            )
            RETURNING id::bigint INTO new_seg_id;

            story_ids := array_append(story_ids, new_seg_id);
        END LOOP;

        IF cardinality(story_ids) > 0 THEN
            INSERT INTO briefing_news_roundups (
                lens_id, user_id, story_segment_ids, blocks, markdown_raw, narration_text,
                source_keys, event_groups, status, model, prompt_version,
                input_tokens, output_tokens, generation_ms, warnings,
                created_at, updated_at
            )
            VALUES (
                rec.lens_id, rec.user_id, story_ids, rec.blocks::jsonb, rec.markdown_raw,
                rec.narration_text, rec.source_keys::jsonb, rec.event_groups::jsonb,
                rec.status, rec.model, rec.prompt_version,
                rec.input_tokens, rec.output_tokens, rec.generation_ms,
                rec.warnings::jsonb, rec.created_at, rec.updated_at
            );
        END IF;

        UPDATE briefing_segments
        SET status = 'compacted',
            updated_at = timezone('UTC', clock_timestamp())
        WHERE id = rec.id;
    END LOOP;
END $$;

ALTER TABLE users ALTER COLUMN reading_experience SET DEFAULT 'stories';

UPDATE users
SET reading_experience = 'stories',
    updated_at = timezone('UTC', clock_timestamp())
WHERE reading_experience <> 'stories';

UPDATE briefing_states
SET version = version + 1;
