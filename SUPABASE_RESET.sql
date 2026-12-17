-- RESET: deletes ALL application data in the public schema (contractors, badges, permits,
-- exam results, course questions, JSA/PPE lists, attachments records, profiles, RPC functions).
-- Auth accounts (Authentication > Users) are NOT touched by this script.
-- Storage files (buckets permit-files, badge-photos) are NOT deleted by this script; empty them in the
-- Storage page of the Supabase dashboard (see the reset notes).
-- Run once in Supabase SQL Editor. This cannot be undone.

DROP SCHEMA IF EXISTS public CASCADE;
CREATE SCHEMA public;
GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;
