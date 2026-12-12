-- 0010: Wallet work moves out of taps, and stands turned back on must be tapped first.
-- Additive, apart from swapping one unique constraint for an equivalent partial index.

-- Wallet: a tap only notes "this pass may have changed" ---------------------------------------

-- A tap, a sign-in or a business edit writes one row here, in its own transaction, and nothing
-- else: no shared lock, no push. The worker reads these, works out what each pass now shows,
-- gives changed passes a change tag and queues their pushes (as the native Wallet does).
-- `since` moves forward when a pass is marked again, so the worker only clears a row it has seen.
CREATE TABLE web_wallet_dirty (
    serial uuid        PRIMARY KEY REFERENCES web_wallet_passes (serial) ON DELETE CASCADE,
    since  timestamptz NOT NULL DEFAULT clock_timestamp()
);

-- A push token belongs to a device, not to one of its passes: the newest token is the one to use.
CREATE TABLE web_wallet_devices (
    device_id  text        PRIMARY KEY CHECK (char_length(device_id) BETWEEN 1 AND 128),
    push_token text        NOT NULL CHECK (push_token ~ '^[0-9a-fA-F]+$' AND char_length(push_token) BETWEEN 32 AND 512),
    updated_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO web_wallet_devices (device_id, push_token, updated_at)
SELECT DISTINCT ON (device_id) device_id, push_token, created_at
FROM web_wallet_registrations
WHERE push_token ~ '^[0-9a-fA-F]+$' AND char_length(push_token) BETWEEN 32 AND 512
ORDER BY device_id, created_at DESC;

-- A guest's pass whose card moved into an account that already had a pass for that business is
-- kept (re-pointed at the account, so it keeps updating) but is no longer the one new downloads get.
ALTER TABLE web_wallet_passes ADD COLUMN superseded boolean NOT NULL DEFAULT false;
ALTER TABLE web_wallet_passes DROP CONSTRAINT web_wallet_passes_customer_id_business_id_key;
CREATE UNIQUE INDEX web_wallet_passes_current_idx ON web_wallet_passes (customer_id, business_id) WHERE NOT superseded;
CREATE INDEX web_wallet_passes_business_idx ON web_wallet_passes (business_id);

ALTER SEQUENCE web_wallet_change_seq OWNED BY web_wallet_passes.change_tag;

-- Stands: turning one back on opens a short window for a real tap --------------------------------

-- While a stand was off, someone holding it could read links without sending them. Turning it
-- back on sets this; the stand only works again after a tap inside the window, and that tap's
-- counter is newer than any link read before it.
ALTER TABLE readers ADD COLUMN rearm_until timestamptz;

INSERT INTO schema_migrations (version) VALUES ('0010_web_wallet_worker');
