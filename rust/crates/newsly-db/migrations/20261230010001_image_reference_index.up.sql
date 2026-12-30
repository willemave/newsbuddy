-- no-transaction
CREATE INDEX CONCURRENTLY contents_image_keys ON public.contents
    USING gin (public.content_image_keys(id, content_metadata));
