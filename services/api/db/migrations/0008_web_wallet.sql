-- 0008: Apple Wallet passes for the website's cards.
--
-- One pass per diner and business: it always shows the diner's open card there. Wallet registers
-- each device that holds the pass (with its push token), and after a stamp or a redemption the API
-- pushes to those devices; Wallet then asks which passes changed and downloads them again.
-- Additive only: nothing existing changes.

CREATE TABLE web_wallet_passes (
    serial         uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
    customer_id    uuid        NOT NULL REFERENCES customers (id) ON DELETE CASCADE,
    business_id    uuid        NOT NULL REFERENCES businesses (id) ON DELETE CASCADE,
    -- The secret Wallet sends back (Authorization: ApplePass <token>). It is inside the pass itself,
    -- so it is kept as is; it only grants reading this pass and registering for its updates.
    auth_token     text        NOT NULL UNIQUE CHECK (auth_token ~ '^[0-9a-f]{48}$'),
    -- What the pass showed when it was last downloaded or pushed (see the API's wallet snapshot), so
    -- a push goes out only when something on it changed.
    shown          text,
    updated_at     timestamptz NOT NULL DEFAULT now(),
    created_at     timestamptz NOT NULL DEFAULT now(),
    UNIQUE (customer_id, business_id)
);

CREATE TABLE web_wallet_registrations (
    serial      uuid        NOT NULL REFERENCES web_wallet_passes (serial) ON DELETE CASCADE,
    device_id   text        NOT NULL CHECK (char_length(device_id) BETWEEN 1 AND 128),
    push_token  text        NOT NULL CHECK (char_length(push_token) BETWEEN 1 AND 200),
    created_at  timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (serial, device_id)
);
CREATE INDEX web_wallet_registrations_device_idx ON web_wallet_registrations (device_id);

INSERT INTO schema_migrations (version) VALUES ('0008_web_wallet');
