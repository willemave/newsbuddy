-- Keep all mirrors, even when they disagree. Changing this function requires
-- rebuilding its expression index before cleanup can use the new rules.
CREATE FUNCTION public.content_image_keys(content_id integer, metadata json)
RETURNS text[] LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
    SELECT ARRAY(
        SELECT substring(url FROM '/static/images/([^?#[:space:]]+)')
        FROM (VALUES
            (metadata ->> 'image_url'), (metadata ->> 'thumbnail_url'),
            (metadata #>> '{domain,image_url}'), (metadata #>> '{domain,thumbnail_url}'),
            (metadata #>> '{processing,image_url}'), (metadata #>> '{processing,thumbnail_url}')
        ) AS refs(url)
        WHERE url LIKE '%/static/images/%'
        UNION ALL
        -- Older rows derive unversioned paths from the content ID.
        SELECT folder || content_id::text || '.png'
        FROM (VALUES ('content/'), ('thumbnails/')) AS folders(folder)
        WHERE COALESCE(metadata ->> 'image_generated_at',
                       metadata #>> '{domain,image_generated_at}',
                       metadata #>> '{processing,image_generated_at}') IS NOT NULL
    )
$$;
