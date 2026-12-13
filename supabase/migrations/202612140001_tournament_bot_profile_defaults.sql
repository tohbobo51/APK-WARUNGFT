-- Default registration details for the official tournament assistant.
-- Additive only: existing profile fields and records are preserved.
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS default_team_name text,
  ADD COLUMN IF NOT EXISTS default_team_representative text,
  ADD COLUMN IF NOT EXISTS default_team_id text;

ALTER TABLE public.profiles
  DROP CONSTRAINT IF EXISTS profiles_default_team_name_len,
  DROP CONSTRAINT IF EXISTS profiles_default_team_representative_len,
  DROP CONSTRAINT IF EXISTS profiles_default_team_id_len;

ALTER TABLE public.profiles
  ADD CONSTRAINT profiles_default_team_name_len CHECK (default_team_name IS NULL OR char_length(default_team_name) <= 60),
  ADD CONSTRAINT profiles_default_team_representative_len CHECK (default_team_representative IS NULL OR char_length(default_team_representative) <= 60),
  ADD CONSTRAINT profiles_default_team_id_len CHECK (default_team_id IS NULL OR char_length(default_team_id) <= 30);
