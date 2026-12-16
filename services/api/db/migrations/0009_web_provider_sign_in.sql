-- 0009: the website can sign in with Apple (and later Google), not only phone and email codes.
--
-- web_sessions.signed_in_with records how this browser signed in, so the page can say "Signed in
-- with Apple". Widening the check only: every existing row still passes.

ALTER TABLE web_sessions
    DROP CONSTRAINT web_sessions_signed_in_with_check,
    ADD CONSTRAINT web_sessions_signed_in_with_check CHECK (signed_in_with IN ('phone', 'email', 'apple', 'google'));

INSERT INTO schema_migrations (version) VALUES ('0009_web_provider_sign_in');
