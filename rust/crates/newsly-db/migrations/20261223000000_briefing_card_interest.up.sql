ALTER TABLE briefing_segments
    ADD COLUMN interest_score integer
    CHECK (interest_score IS NULL OR (segment_kind = 'card' AND interest_score BETWEEN 1 AND 5));
