-- SEC-1 follow-up from the checks.sql coverage pass.
--
-- 1. Supabase's default table grants include TRUNCATE, REFERENCES, and TRIGGER for the
--    client roles. TRUNCATE ignores row-level security: a session as `authenticated`
--    could empty 45 public tables. PostgREST never issues these, so clients lose nothing.
--    Revoke them everywhere and from the default privileges for future tables.
-- 2. roads_update_own and venue_notes_update_own (20261115220000) are dead: UPDATE was
--    never granted on either table and no client edits them. Drop the policies.

revoke truncate, references, trigger on all tables in schema public from anon, authenticated;
alter default privileges for role postgres in schema public
  revoke truncate, references, trigger on tables from anon, authenticated;

drop policy roads_update_own on public.roads;
drop policy venue_notes_update_own on public.venue_notes;
