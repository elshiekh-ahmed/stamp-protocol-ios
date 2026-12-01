-- 0009: Wallet updates that survive a crash, and tap requests that are safe to retry.
-- Additive only: nothing existing changes meaning.

-- Wallet pushes --------------------------------------------------------------------------------

-- Wallet asks "which passes changed since <tag>". A sequence number, given out while holding one
-- lock until commit, can't skip a change that commits late, as a timestamp could.
CREATE SEQUENCE web_wallet_change_seq;
ALTER TABLE web_wallet_passes ADD COLUMN change_tag bigint NOT NULL DEFAULT nextval('web_wallet_change_seq');

-- One pending push per device, written in the same transaction as the stamp that needs it. A worker
-- sends it and retries with backoff until Apple accepts it. `generation` goes up when a newer change
-- arrives, so a push that was in flight never deletes a newer job.
CREATE TABLE web_wallet_jobs (
    device_id    text        PRIMARY KEY CHECK (char_length(device_id) BETWEEN 1 AND 128),
    generation   bigint      NOT NULL DEFAULT 1,
    attempts     integer     NOT NULL DEFAULT 0 CHECK (attempts >= 0),
    next_attempt timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX web_wallet_jobs_due_idx ON web_wallet_jobs (next_attempt);

-- Tap requests ---------------------------------------------------------------------------------

-- The page sends a random request ID with each tap. If the answer is lost (a dropped connection),
-- sending the same ID and link again returns the first answer instead of "already used". The ID is
-- bound to the link by a hash, so it can't be pointed at another tap. Kept for two days.
CREATE TABLE web_tap_requests (
    request_id   uuid        PRIMARY KEY,
    link_hash    bytea       NOT NULL CHECK (octet_length(link_hash) = 32),
    -- The diner the tap was for; NULL when it stamped no one (a stand being linked, a replay).
    customer_id  uuid        REFERENCES customers (id) ON DELETE CASCADE,
    result       jsonb       NOT NULL,
    created_at   timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX web_tap_requests_created_idx ON web_tap_requests (created_at);

INSERT INTO schema_migrations (version) VALUES ('0009_web_reliability');
