-- 0013: an owner asking for a stand, and pausing their card, from the business site.
--
-- One open request per business is enough: asking again replaces the address, and linking a stand
-- clears it. Additive and nullable, so the running
-- backend keeps working while this is applied. Apply it before deploying the backend that reads these columns.

ALTER TABLE businesses
    ADD COLUMN stand_address text CHECK (char_length(stand_address) BETWEEN 1 AND 800),
    ADD COLUMN stand_requested_at timestamptz,
    ADD COLUMN paused_at timestamptz,
    ADD CONSTRAINT businesses_stand_request_check CHECK ((stand_address IS NULL) = (stand_requested_at IS NULL));

INSERT INTO schema_migrations (version) VALUES ('0013_owner_setup');
