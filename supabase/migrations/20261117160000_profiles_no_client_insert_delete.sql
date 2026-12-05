-- SAFE-6 / ACC-12: profiles are created by the signup trigger (handle_new_user) and removed
-- with the auth user (delete_account, cascade). Clients never insert or delete them, but
-- profiles_insert_self and profiles_delete_self (W0-C) let a suspended user delete their
-- own profile and insert a fresh one with suspended_at null: suspension evasion, found by
-- the checks.sql coverage pass. Drop both policies and the privileges behind them.

drop policy profiles_insert_self on public.profiles;
drop policy profiles_delete_self on public.profiles;
revoke insert, delete on public.profiles from anon, authenticated;
