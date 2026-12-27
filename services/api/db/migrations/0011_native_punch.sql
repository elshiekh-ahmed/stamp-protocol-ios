-- 0011: the punch shape a place's stamps are drawn in, for native (chip) cafes.
--
-- Published cards keep theirs in program_versions.theme ("punch"), which needs no schema change. Null means a bean,
-- like every card before this. Additive and nullable: a backend that doesn't know about it keeps working.
-- The list matches PunchShape in the app and PunchShapes.cs / validation.ts in the APIs.

ALTER TABLE native_cafes ADD COLUMN punch text CHECK (punch IN (
    'bean', 'book', 'bread', 'cup', 'flower', 'paw', 'scissors', 'star', 'heart', 'leaf'));

INSERT INTO schema_migrations (version) VALUES ('0011_native_punch');
