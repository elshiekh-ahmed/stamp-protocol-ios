-- 0010: using a free drink by scanning the cafe's stand (POST /api/v1/redemptions).
--
-- A scan that uses a reward is a native_events row like a stamp, so the same request ID and chip counter
-- rules stop it counting twice. redeemed_at (the same ISO text as native_cards.updated_at) marks it as a use;
-- it stays null for a stamp. Additive and nullable: a backend that doesn't know about it keeps working.

ALTER TABLE native_events ADD COLUMN redeemed_at text;
CREATE INDEX native_events_redeemed_idx ON native_events (card_id, seq) WHERE redeemed_at IS NOT NULL;

INSERT INTO schema_migrations (version) VALUES ('0010_native_redeem');
