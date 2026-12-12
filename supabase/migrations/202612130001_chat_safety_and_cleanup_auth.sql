-- Protect the unauthenticated gateway route with a high-entropy secret kept only in Vault.
-- The cron sends this value; the Edge Function checks it through a service-role-only RPC.
SELECT vault.create_secret(encode(gen_random_bytes(32), 'hex'), 'warungft_cleanup_cron_token');

CREATE OR REPLACE FUNCTION public.verify_chat_cleanup_token(candidate text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, vault, pg_temp
AS $$
  SELECT COALESCE(
    candidate IS NOT NULL
    AND candidate = (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'warungft_cleanup_cron_token' LIMIT 1),
    false
  );
$$;
REVOKE ALL ON FUNCTION public.verify_chat_cleanup_token(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.verify_chat_cleanup_token(text) TO service_role;

-- Prefix-only search with a three-character minimum substantially reduces enumeration.
CREATE OR REPLACE FUNCTION public.search_profiles(search_query text)
RETURNS TABLE(id uuid, username text, display_name text, avatar_path text, bio text, avatar_updated_at timestamptz)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, auth, pg_temp
AS $$
DECLARE q text := lower(trim(COALESCE(search_query, '')));
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF char_length(q) < 3 THEN RETURN; END IF;
  RETURN QUERY
    SELECT p.id, p.username, p.display_name, p.avatar_path, p.bio, p.avatar_updated_at
    FROM public.profiles p
    WHERE p.id <> auth.uid() AND p.username IS NOT NULL
      AND lower(p.username) LIKE replace(replace(replace(q, E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_') || '%' ESCAPE E'\\'
    ORDER BY lower(p.username) LIMIT 25;
END;
$$;
REVOKE ALL ON FUNCTION public.search_profiles(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.search_profiles(text) TO authenticated;

CREATE TABLE IF NOT EXISTS public.user_blocks (
  blocker_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  blocked_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (blocker_id, blocked_id),
  CHECK (blocker_id <> blocked_id)
);
ALTER TABLE public.user_blocks ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS user_blocks_read_own ON public.user_blocks;
CREATE POLICY user_blocks_read_own ON public.user_blocks FOR SELECT TO authenticated USING (blocker_id = auth.uid());
DROP POLICY IF EXISTS user_blocks_insert_own ON public.user_blocks;
CREATE POLICY user_blocks_insert_own ON public.user_blocks FOR INSERT TO authenticated WITH CHECK (blocker_id = auth.uid());
DROP POLICY IF EXISTS user_blocks_delete_own ON public.user_blocks;
CREATE POLICY user_blocks_delete_own ON public.user_blocks FOR DELETE TO authenticated USING (blocker_id = auth.uid());
GRANT SELECT, INSERT, DELETE ON public.user_blocks TO authenticated;

CREATE TABLE IF NOT EXISTS public.user_reports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  reporter_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  reported_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  conversation_id uuid REFERENCES public.direct_conversations(id) ON DELETE SET NULL,
  reason text NOT NULL CHECK (char_length(trim(reason)) BETWEEN 3 AND 1000),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (reporter_id <> reported_id)
);
ALTER TABLE public.user_reports ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.user_reports FROM PUBLIC, anon, authenticated;
CREATE OR REPLACE FUNCTION public.report_chat_user(target_user_id uuid, report_reason text, target_conversation_id uuid DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, pg_temp AS $$
DECLARE me uuid := auth.uid(); report_id uuid;
BEGIN
  IF me IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF target_user_id IS NULL OR target_user_id = me OR char_length(trim(COALESCE(report_reason,''))) NOT BETWEEN 3 AND 1000 THEN
    RAISE EXCEPTION 'Invalid report';
  END IF;
  IF target_conversation_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.direct_conversations c WHERE c.id = target_conversation_id
    AND ((c.user_a = me AND c.user_b = target_user_id) OR (c.user_b = me AND c.user_a = target_user_id))
  ) THEN RAISE EXCEPTION 'Conversation not found'; END IF;
  INSERT INTO public.user_reports(reporter_id, reported_id, conversation_id, reason)
  VALUES(me, target_user_id, target_conversation_id, trim(report_reason)) RETURNING id INTO report_id;
  RETURN report_id;
END; $$;
REVOKE ALL ON FUNCTION public.report_chat_user(uuid,text,uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.report_chat_user(uuid,text,uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.block_chat_user(target_user_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, pg_temp AS $$
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF target_user_id IS NULL OR target_user_id = auth.uid() THEN RAISE EXCEPTION 'Invalid target'; END IF;
  INSERT INTO public.user_blocks(blocker_id, blocked_id) VALUES(auth.uid(), target_user_id) ON CONFLICT DO NOTHING;
END; $$;
REVOKE ALL ON FUNCTION public.block_chat_user(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.block_chat_user(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.enforce_direct_message_rate_limit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, pg_temp AS $$
DECLARE conversation public.direct_conversations%ROWTYPE;
BEGIN
  SELECT * INTO conversation FROM public.direct_conversations WHERE id = NEW.conversation_id;
  IF NOT FOUND OR (auth.uid() IS NOT NULL AND NEW.sender_id <> auth.uid()) THEN RAISE EXCEPTION 'Invalid conversation sender'; END IF;
  IF EXISTS (SELECT 1 FROM public.user_blocks b WHERE
    (b.blocker_id = NEW.sender_id AND b.blocked_id = CASE WHEN conversation.user_a = NEW.sender_id THEN conversation.user_b ELSE conversation.user_a END)
    OR (b.blocker_id = CASE WHEN conversation.user_a = NEW.sender_id THEN conversation.user_b ELSE conversation.user_a END AND b.blocked_id = NEW.sender_id)
  ) THEN RAISE EXCEPTION 'CHAT_USER_BLOCKED: Messaging is unavailable'; END IF;
  IF (SELECT count(*) FROM public.direct_messages dm WHERE dm.sender_id = NEW.sender_id AND dm.created_at > now() - interval '1 minute') >= 20 THEN
    RAISE EXCEPTION 'CHAT_RATE_LIMIT: Maximum 20 messages per minute';
  END IF;
  RETURN NEW;
END; $$;
DROP TRIGGER IF EXISTS direct_messages_safety_guard ON public.direct_messages;
CREATE TRIGGER direct_messages_safety_guard BEFORE INSERT ON public.direct_messages
FOR EACH ROW EXECUTE FUNCTION public.enforce_direct_message_rate_limit();

-- Replace the active schedule with Vault-backed auth. The token never enters source control.
SELECT cron.unschedule(jobid) FROM cron.job WHERE jobname = 'warungft-chat-relay-cleanup';
SELECT cron.schedule(
  'warungft-chat-relay-cleanup', '23 3 * * *',
  $$SELECT net.http_post(
    url := 'https://oyqsiluiisomctsfuciz.supabase.co/functions/v1/cleanup-chat-relay',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-warungft-cron-token', (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'warungft_cleanup_cron_token' LIMIT 1)
    ),
    body := '{}'::jsonb,
    timeout_milliseconds := 120000
  );$$
);
