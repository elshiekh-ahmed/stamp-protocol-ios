-- 0012: a photo of the place itself, shown across the top of its page when a customer opens the card.
--
-- It belongs to the business, like the logo, so changing it doesn't publish a new version of the card. Additive and
-- nullable: a backend that doesn't know about it keeps working, and every place starts without one.

ALTER TABLE images DROP CONSTRAINT images_kind_check;
ALTER TABLE images ADD CONSTRAINT images_kind_check CHECK (kind IN ('logo', 'cover', 'store'));

ALTER TABLE businesses
    ADD COLUMN store_photo_key text CHECK (char_length(store_photo_key) BETWEEN 1 AND 200),
    ADD CONSTRAINT businesses_store_photo_key_fkey
        FOREIGN KEY (store_photo_key, id) REFERENCES images (storage_key, business_id);
CREATE INDEX businesses_store_photo_key_idx ON businesses (store_photo_key) WHERE store_photo_key IS NOT NULL;

INSERT INTO schema_migrations (version) VALUES ('0012_store_photo');
