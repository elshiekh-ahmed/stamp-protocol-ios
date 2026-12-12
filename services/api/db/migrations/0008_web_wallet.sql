-- 0008: Apple Wallet passes for the website's cards.
--
-- One pass per diner and business: it always shows the diner's open card there. Wallet registers
-- each device that holds the pass, with the device's push token. A stamp, redemption, sign-in or
-- business edit marks the diner's passes (web_wallet_dirty) in its own transaction; a worker then
-- works out which passes changed, gives them a new change tag and queues a push for each device
-- (web_wallet_jobs), retrying until Apple accepts it. Wallet then asks which passes changed and
-- downloads them again.
-- Additive only: nothing existing changes.

-- Wallet asks "which passes changed since <tag>". A sequence number, given out while holding one
-- lock until commit, can't skip a change that commits late, as a timestamp could.
CREATE SEQUENCE web_wallet_change_seq;

CREATE TABLE web_wallet_passes (
    serial         uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
    customer_id    uuid        NOT NULL REFERENCES customers (id) ON DELETE CASCADE,
    business_id    uuid        NOT NULL REFERENCES businesses (id) ON DELETE CASCADE,
    -- The secret Wallet sends back (Authorization: ApplePass <token>). It is inside the pass itself,
    -- so it is kept as is; it only grants reading this pass and registering for its updates.
    auth_token     text        NOT NULL UNIQUE CHECK (auth_token ~ '^[0-9a-f]{48}$'),
    -- What the pass showed when it last changed (see the API's wallet snapshot), so a push goes out
    -- only when something on it changed.
    shown          text,
    change_tag     bigint      NOT NULL DEFAULT nextval('web_wallet_change_seq'),
    -- A guest's pass whose card moved into an account that already had a pass for that business is
    -- kept (re-pointed at the account, so it keeps updating) but is no longer the one new downloads get.
    superseded     boolean     NOT NULL DEFAULT false,
    updated_at     timestamptz NOT NULL DEFAULT now(),
    created_at     timestamptz NOT NULL DEFAULT now()
);
ALTER SEQUENCE web_wallet_change_seq OWNED BY web_wallet_passes.change_tag;
CREATE UNIQUE INDEX web_wallet_passes_current_idx ON web_wallet_passes (customer_id, business_id) WHERE NOT superseded;
CREATE INDEX web_wallet_passes_business_idx ON web_wallet_passes (business_id);

-- The devices Wallet registered for a pass's updates.
CREATE TABLE web_wallet_registrations (
    serial      uuid        NOT NULL REFERENCES web_wallet_passes (serial) ON DELETE CASCADE,
    device_id   text        NOT NULL CHECK (char_length(device_id) BETWEEN 1 AND 128),
    created_at  timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (serial, device_id)
);
CREATE INDEX web_wallet_registrations_device_idx ON web_wallet_registrations (device_id);

-- A push token belongs to a device, not to one of its passes: the newest token is the one to use.
CREATE TABLE web_wallet_devices (
    device_id  text        PRIMARY KEY CHECK (char_length(device_id) BETWEEN 1 AND 128),
    push_token text        NOT NULL CHECK (push_token ~ '^[0-9a-fA-F]+$' AND char_length(push_token) BETWEEN 32 AND 200),
    updated_at timestamptz NOT NULL DEFAULT now()
);

-- Passes that may show something new. `since` moves forward when a pass is marked again, so the
-- worker only clears a mark it has seen.
CREATE TABLE web_wallet_dirty (
    serial uuid        PRIMARY KEY REFERENCES web_wallet_passes (serial) ON DELETE CASCADE,
    since  timestamptz NOT NULL DEFAULT clock_timestamp()
);

-- One pending push per device. `generation` goes up when a newer change arrives, so a push that was
-- in flight never deletes a newer job.
CREATE TABLE web_wallet_jobs (
    device_id    text        PRIMARY KEY CHECK (char_length(device_id) BETWEEN 1 AND 128),
    generation   bigint      NOT NULL DEFAULT 1,
    attempts     integer     NOT NULL DEFAULT 0 CHECK (attempts >= 0),
    next_attempt timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX web_wallet_jobs_due_idx ON web_wallet_jobs (next_attempt);

INSERT INTO schema_migrations (version) VALUES ('0008_web_wallet');
