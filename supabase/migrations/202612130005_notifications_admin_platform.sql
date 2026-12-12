-- Credential-independent groundwork for FCM and remote app controls.
-- No push delivery is performed by this migration. Senders must run in a trusted server
-- environment and use service_role credentials outside the client application.

-- Authorization follows the server-controlled profile role used by this application.
CREATE OR REPLACE FUNCTION public.is_warungft_admin()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,public,auth,pg_temp AS $$
  SELECT EXISTS (SELECT 1 FROM public.profiles p
    WHERE p.id=auth.uid() AND p.role IN ('owner','admin'))
$$;
REVOKE ALL ON FUNCTION public.is_warungft_admin() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.is_warungft_admin() TO authenticated;
CREATE OR REPLACE FUNCTION public.is_warungft_owner()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,public,auth,pg_temp AS $$
  SELECT EXISTS (SELECT 1 FROM public.profiles p
    WHERE p.id=auth.uid() AND p.role='owner')
$$;
REVOKE ALL ON FUNCTION public.is_warungft_owner() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.is_warungft_owner() TO authenticated;

CREATE TABLE IF NOT EXISTS public.admin_audit_log (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  actor_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  action text NOT NULL CHECK (char_length(action) BETWEEN 1 AND 100),
  target_id uuid,
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (octet_length(metadata::text) <= 4000),
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.admin_audit_log ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.admin_audit_log FROM PUBLIC,anon,authenticated;
GRANT ALL ON public.admin_audit_log TO service_role;

ALTER TABLE public.user_reports ADD COLUMN IF NOT EXISTS status text NOT NULL DEFAULT 'open'
  CHECK (status IN ('open','reviewed','actioned','dismissed'));
ALTER TABLE public.user_reports ADD COLUMN IF NOT EXISTS reviewed_by uuid REFERENCES auth.users(id) ON DELETE SET NULL;
ALTER TABLE public.user_reports ADD COLUMN IF NOT EXISTS reviewed_at timestamptz;

CREATE OR REPLACE FUNCTION public.arena_guard_profile_role()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path=pg_catalog,public,auth,pg_temp AS $$
BEGIN
 IF NEW.role IS DISTINCT FROM OLD.role AND COALESCE(auth.role(),'')<>'service_role'
   AND NOT (current_setting('warungft.role_change_authorized',true)='on' AND public.is_warungft_owner()) THEN
   RAISE EXCEPTION 'Role can only be changed by an owner RPC or trusted server action' USING ERRCODE='42501';
 END IF;
 RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.set_chat_profile_role(p_target uuid,p_role text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
DECLARE me uuid:=auth.uid(); old_role text;
BEGIN
 IF me IS NULL OR NOT public.is_warungft_owner() THEN RAISE EXCEPTION 'Owner role required'; END IF;
 IF p_target IS NULL OR p_target=me OR p_role NOT IN ('admin','user') THEN RAISE EXCEPTION 'Invalid role change'; END IF;
 SELECT role INTO old_role FROM public.profiles WHERE id=p_target FOR UPDATE;
 IF NOT FOUND OR old_role='owner' THEN RAISE EXCEPTION 'Target unavailable'; END IF;
 PERFORM set_config('warungft.role_change_authorized','on',true);
 UPDATE public.profiles SET role=p_role WHERE id=p_target;
 INSERT INTO public.admin_audit_log(actor_id,action,target_id,metadata)
 VALUES(me,'profile_role_change',p_target,jsonb_build_object('from',old_role,'to',p_role));
END $$;
REVOKE ALL ON FUNCTION public.set_chat_profile_role(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.set_chat_profile_role(uuid,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.list_admin_accounts()
RETURNS TABLE(user_id uuid,username text,display_name text,role text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
 SELECT p.id,p.username,p.display_name,p.role FROM public.profiles p
 WHERE public.is_warungft_owner() AND p.role IN ('admin','user')
 ORDER BY CASE p.role WHEN 'admin' THEN 0 ELSE 1 END,lower(COALESCE(p.username,'')) LIMIT 500
$$;
REVOKE ALL ON FUNCTION public.list_admin_accounts() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.list_admin_accounts() TO authenticated;

CREATE OR REPLACE FUNCTION public.list_open_chat_reports()
RETURNS TABLE(report_id uuid,reporter_id uuid,reported_id uuid,reported_username text,conversation_id uuid,reason text,created_at timestamptz,status text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
 SELECT r.id,r.reporter_id,r.reported_id,p.username,r.conversation_id,r.reason,r.created_at,r.status
 FROM public.user_reports r LEFT JOIN public.profiles p ON p.id=r.reported_id
 WHERE public.is_warungft_admin() AND r.status='open'
 ORDER BY r.created_at LIMIT 200
$$;
REVOKE ALL ON FUNCTION public.list_open_chat_reports() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.list_open_chat_reports() TO authenticated;

CREATE OR REPLACE FUNCTION public.review_chat_report(p_report uuid,p_status text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
BEGIN
 IF auth.uid() IS NULL OR NOT public.is_warungft_admin() OR p_status NOT IN ('reviewed','actioned','dismissed') THEN RAISE EXCEPTION 'Invalid report review'; END IF;
 UPDATE public.user_reports SET status=p_status,reviewed_by=auth.uid(),reviewed_at=now() WHERE id=p_report AND status='open';
 IF NOT FOUND THEN RAISE EXCEPTION 'Report unavailable'; END IF;
 INSERT INTO public.admin_audit_log(actor_id,action,target_id,metadata)
 VALUES(auth.uid(),'report_review',p_report,jsonb_build_object('status',p_status));
END $$;
REVOKE ALL ON FUNCTION public.review_chat_report(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.review_chat_report(uuid,text) TO authenticated;

-- Device registrations are scoped to the authenticated owner. A token is globally unique
-- so a token cannot be registered concurrently to multiple accounts.
CREATE TABLE IF NOT EXISTS public.fcm_device_tokens (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  token text NOT NULL CHECK (char_length(token) BETWEEN 1 AND 4096),
  platform text NOT NULL CHECK (platform IN ('android', 'ios', 'web', 'other')),
  device_id text CHECK (device_id IS NULL OR char_length(device_id) <= 255),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  revoked_at timestamptz,
  UNIQUE (token)
);
CREATE INDEX IF NOT EXISTS fcm_device_tokens_user_active_idx
  ON public.fcm_device_tokens (user_id) WHERE revoked_at IS NULL;
ALTER TABLE public.fcm_device_tokens ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS fcm_device_tokens_select_own ON public.fcm_device_tokens;
CREATE POLICY fcm_device_tokens_select_own ON public.fcm_device_tokens
  FOR SELECT TO authenticated USING (user_id = (SELECT auth.uid()));
DROP POLICY IF EXISTS fcm_device_tokens_insert_own ON public.fcm_device_tokens;
CREATE POLICY fcm_device_tokens_insert_own ON public.fcm_device_tokens
  FOR INSERT TO authenticated WITH CHECK (user_id = (SELECT auth.uid()));
DROP POLICY IF EXISTS fcm_device_tokens_update_own ON public.fcm_device_tokens;
CREATE POLICY fcm_device_tokens_update_own ON public.fcm_device_tokens
  FOR UPDATE TO authenticated USING (user_id = (SELECT auth.uid()))
  WITH CHECK (user_id = (SELECT auth.uid()));
DROP POLICY IF EXISTS fcm_device_tokens_delete_own ON public.fcm_device_tokens;
CREATE POLICY fcm_device_tokens_delete_own ON public.fcm_device_tokens
  FOR DELETE TO authenticated USING (user_id = (SELECT auth.uid()));
REVOKE ALL ON public.fcm_device_tokens FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.fcm_device_tokens TO authenticated;
GRANT ALL ON public.fcm_device_tokens TO service_role;

-- Remote app policy. Authenticated clients may read the singleton config; only server-
-- verified profile admins may mutate it. Service-role access remains server-only.
CREATE TABLE IF NOT EXISTS public.app_runtime_settings (
  id boolean PRIMARY KEY DEFAULT true CHECK (id),
  min_supported_version text NOT NULL DEFAULT '0.0.0'
    CHECK (char_length(min_supported_version) BETWEEN 1 AND 32),
  maintenance_mode boolean NOT NULL DEFAULT false,
  maintenance_message text NOT NULL DEFAULT ''
    CHECK (char_length(maintenance_message) <= 1000),
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL
);
INSERT INTO public.app_runtime_settings (id) VALUES (true) ON CONFLICT (id) DO NOTHING;
ALTER TABLE public.app_runtime_settings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS app_runtime_settings_read_authenticated ON public.app_runtime_settings;
CREATE POLICY app_runtime_settings_read_authenticated ON public.app_runtime_settings
  FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS app_runtime_settings_admin_insert ON public.app_runtime_settings;
CREATE POLICY app_runtime_settings_admin_insert ON public.app_runtime_settings
  FOR INSERT TO authenticated WITH CHECK (public.is_warungft_owner());
DROP POLICY IF EXISTS app_runtime_settings_admin_update ON public.app_runtime_settings;
CREATE POLICY app_runtime_settings_admin_update ON public.app_runtime_settings
  FOR UPDATE TO authenticated USING (public.is_warungft_owner())
  WITH CHECK (public.is_warungft_owner());
DROP POLICY IF EXISTS app_runtime_settings_admin_delete ON public.app_runtime_settings;
CREATE POLICY app_runtime_settings_admin_delete ON public.app_runtime_settings
  FOR DELETE TO authenticated USING (public.is_warungft_owner());
REVOKE ALL ON public.app_runtime_settings FROM PUBLIC, anon;
GRANT SELECT ON public.app_runtime_settings TO authenticated;
GRANT INSERT, UPDATE, DELETE ON public.app_runtime_settings TO authenticated;
GRANT ALL ON public.app_runtime_settings TO service_role;

-- Announcements are admin-managed; authenticated users see only currently published rows.
CREATE TABLE IF NOT EXISTS public.app_announcements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL CHECK (char_length(trim(title)) BETWEEN 1 AND 160),
  body text NOT NULL CHECK (char_length(trim(body)) BETWEEN 1 AND 10000),
  is_published boolean NOT NULL DEFAULT false,
  published_at timestamptz,
  starts_at timestamptz,
  ends_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  CHECK (ends_at IS NULL OR starts_at IS NULL OR ends_at > starts_at)
);
CREATE INDEX IF NOT EXISTS app_announcements_visible_idx
  ON public.app_announcements (published_at DESC)
  WHERE is_published;
ALTER TABLE public.app_announcements ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS app_announcements_read_published ON public.app_announcements;
CREATE POLICY app_announcements_read_published ON public.app_announcements
  FOR SELECT TO authenticated USING (
    is_published
    AND (starts_at IS NULL OR starts_at <= now())
    AND (ends_at IS NULL OR ends_at > now())
  );
DROP POLICY IF EXISTS app_announcements_admin_select ON public.app_announcements;
CREATE POLICY app_announcements_admin_select ON public.app_announcements
  FOR SELECT TO authenticated USING (public.is_warungft_admin());
DROP POLICY IF EXISTS app_announcements_admin_insert ON public.app_announcements;
CREATE POLICY app_announcements_admin_insert ON public.app_announcements
  FOR INSERT TO authenticated WITH CHECK (public.is_warungft_admin());
DROP POLICY IF EXISTS app_announcements_admin_update ON public.app_announcements;
CREATE POLICY app_announcements_admin_update ON public.app_announcements
  FOR UPDATE TO authenticated USING (public.is_warungft_admin())
  WITH CHECK (public.is_warungft_admin());
DROP POLICY IF EXISTS app_announcements_admin_delete ON public.app_announcements;
CREATE POLICY app_announcements_admin_delete ON public.app_announcements
  FOR DELETE TO authenticated USING (public.is_warungft_admin());
REVOKE ALL ON public.app_announcements FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.app_announcements TO authenticated;
GRANT ALL ON public.app_announcements TO service_role;

-- Queue/audit data is intentionally inaccessible to client roles. This migration does
-- not create a sender, enqueue RPC, or claim that notifications are being delivered.
CREATE TABLE IF NOT EXISTS public.notification_outbox (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  announcement_id uuid REFERENCES public.app_announcements(id) ON DELETE SET NULL,
  title text NOT NULL CHECK (char_length(trim(title)) BETWEEN 1 AND 160),
  body text NOT NULL CHECK (char_length(trim(body)) BETWEEN 1 AND 4000),
  payload jsonb NOT NULL DEFAULT '{}'::jsonb,
  status text NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending', 'processing', 'sent', 'failed', 'cancelled')),
  created_at timestamptz NOT NULL DEFAULT now(),
  processed_at timestamptz,
  last_error text CHECK (last_error IS NULL OR char_length(last_error) <= 2000)
);
CREATE INDEX IF NOT EXISTS notification_outbox_pending_idx
  ON public.notification_outbox (created_at) WHERE status = 'pending';
ALTER TABLE public.notification_outbox ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.notification_outbox FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.notification_outbox TO service_role;
