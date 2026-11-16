-- ============================================================================
-- UM-AR Nav — user_profiles.session_start and last_seen
--
-- The app writes both on every sign-in (lib/core/utils/session_service.dart,
-- lib/data/repositories/auth_repository.dart) and reads session_start to end
-- a signed-in session after AppConfig.userSessionHours (8 h). No other SQL
-- file defines them, so a fresh database may not have them; without
-- session_start the app falls back to the phone's own copy of the time.
--
-- Safe to run more than once: it only adds what is missing, and never
-- changes or deletes existing rows or values. NOT run automatically — paste
-- it into the Supabase SQL editor.
--
-- Both are timestamptz: the app always sends UTC ISO-8601 strings.
-- Who can write them is unchanged: the user app updates its own row under
-- the existing user_profiles policies, and the role guard in the admin app's
-- db/user_roles.sql only watches role, is_verified and is_active.
-- ============================================================================

alter table public.user_profiles
  add column if not exists session_start timestamptz;

alter table public.user_profiles
  add column if not exists last_seen timestamptz;

-- Make the new columns visible to PostgREST immediately.
notify pgrst, 'reload schema';

-- Check (optional): both columns and their types.
-- select column_name, data_type
--   from information_schema.columns
--  where table_schema = 'public'
--    and table_name = 'user_profiles'
--    and column_name in ('session_start', 'last_seen');
