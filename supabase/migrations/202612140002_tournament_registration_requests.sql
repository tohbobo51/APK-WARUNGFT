-- Registration requests are an intake record only. This does not reserve a slot,
-- verify payment, join a group, or sync a roster to the scoring website.
CREATE TABLE public.tournament_registration_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  tournament_id text NOT NULL CHECK (char_length(tournament_id) BETWEEN 1 AND 100),
  tournament_name text NOT NULL CHECK (char_length(trim(tournament_name)) BETWEEN 1 AND 60),
  team_name text NOT NULL CHECK (char_length(trim(team_name)) BETWEEN 1 AND 60),
  representative_name text NOT NULL CHECK (char_length(trim(representative_name)) BETWEEN 1 AND 60),
  team_id text CHECK (team_id IS NULL OR char_length(team_id) <= 30),
  status text NOT NULL DEFAULT 'requested' CHECK (status IN ('requested','accepted','declined','withdrawn')),
  submit_token uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT tournament_registration_request_idempotency UNIQUE(user_id, submit_token)
);

CREATE INDEX tournament_registration_requests_user_created_idx
  ON public.tournament_registration_requests(user_id, created_at DESC);

ALTER TABLE public.tournament_registration_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.tournament_registration_requests FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.tournament_registration_requests TO authenticated;

CREATE POLICY tournament_registration_requests_read_own
  ON public.tournament_registration_requests
  FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()));

CREATE OR REPLACE FUNCTION public.submit_tournament_registration_request(
  p_tournament_id text,
  p_tournament_name text,
  p_team_name text,
  p_representative_name text,
  p_team_id text,
  p_save_profile boolean,
  p_submit_token uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, pg_temp
AS $$
DECLARE
  me uuid := auth.uid();
  request_id uuid;
  clean_team text := trim(COALESCE(p_team_name, ''));
  clean_representative text := trim(COALESCE(p_representative_name, ''));
  clean_team_id text := NULLIF(trim(COALESCE(p_team_id, '')), '');
  clean_tournament_name text := trim(COALESCE(p_tournament_name, ''));
BEGIN
  IF me IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF p_submit_token IS NULL
     OR p_tournament_id IS NULL OR char_length(trim(p_tournament_id)) NOT BETWEEN 1 AND 100
     OR char_length(clean_tournament_name) NOT BETWEEN 1 AND 60
     OR char_length(clean_team) NOT BETWEEN 1 AND 60
     OR char_length(clean_representative) NOT BETWEEN 1 AND 60
     OR char_length(COALESCE(clean_team_id, '')) > 30 THEN
    RAISE EXCEPTION 'Invalid tournament registration request';
  END IF;

  IF COALESCE(p_save_profile, false) THEN
    UPDATE public.profiles
       SET default_team_name = clean_team,
           default_team_representative = clean_representative,
           default_team_id = clean_team_id,
           updated_at = now()
     WHERE id = me;
    IF NOT FOUND THEN RAISE EXCEPTION 'Profile not found'; END IF;
  END IF;

  INSERT INTO public.tournament_registration_requests(
    user_id, tournament_id, tournament_name, team_name, representative_name,
    team_id, submit_token
  ) VALUES (
    me, trim(p_tournament_id), clean_tournament_name, clean_team, clean_representative,
    clean_team_id, p_submit_token
  ) ON CONFLICT (user_id, submit_token) DO NOTHING
  RETURNING id INTO request_id;

  IF request_id IS NULL THEN
    SELECT id INTO request_id FROM public.tournament_registration_requests
     WHERE user_id = me AND submit_token = p_submit_token;
  END IF;
  RETURN request_id;
END;
$$;

REVOKE ALL ON FUNCTION public.submit_tournament_registration_request(text,text,text,text,text,boolean,uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_tournament_registration_request(text,text,text,text,text,boolean,uuid) TO authenticated;
