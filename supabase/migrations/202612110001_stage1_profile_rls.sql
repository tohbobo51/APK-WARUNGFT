-- Applied to connected project: stage1_profile_rls_hardening
-- Existing public.profiles table was retained. This file documents the additive changes.
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public' AND tablename='profiles' AND policyname='authenticated_insert_own_user_profile') THEN
    CREATE POLICY authenticated_insert_own_user_profile ON public.profiles
      FOR INSERT TO authenticated WITH CHECK (id = (SELECT auth.uid()) AND role = 'user');
  END IF;
END $$;
CREATE OR REPLACE FUNCTION public.arena_guard_profile_role()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path=public AS $$
BEGIN
  IF NEW.role IS DISTINCT FROM OLD.role AND COALESCE(auth.role(), '') <> 'service_role' THEN
    RAISE EXCEPTION 'Role can only be changed by a trusted server action' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS arena_profiles_role_guard ON public.profiles;
CREATE TRIGGER arena_profiles_role_guard BEFORE UPDATE OF role ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.arena_guard_profile_role();
