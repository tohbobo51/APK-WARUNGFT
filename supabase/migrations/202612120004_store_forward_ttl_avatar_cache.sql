-- Store-and-forward chat: retain only undelivered relay data; local clients keep history.
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS avatar_updated_at timestamptz NOT NULL DEFAULT now();

ALTER TABLE public.direct_messages
  ADD COLUMN IF NOT EXISTS expires_at timestamptz NOT NULL DEFAULT (now() + interval '14 days');
UPDATE public.direct_messages SET expires_at = created_at + interval '14 days' WHERE expires_at IS NULL;
ALTER TABLE public.direct_messages ALTER COLUMN expires_at SET DEFAULT (now() + interval '14 days');
CREATE INDEX IF NOT EXISTS direct_messages_expiry_idx ON public.direct_messages (expires_at);

ALTER TABLE public.direct_messages DROP CONSTRAINT IF EXISTS direct_messages_attachment_metadata;
ALTER TABLE public.direct_messages ADD CONSTRAINT direct_messages_attachment_metadata CHECK (
  (attachment_path IS NULL AND attachment_name IS NULL AND attachment_mime IS NULL AND attachment_size IS NULL)
  OR (attachment_path IS NOT NULL AND attachment_name IS NOT NULL AND attachment_mime IS NOT NULL
      AND attachment_size BETWEEN 1 AND 10485760)
);

UPDATE storage.buckets SET file_size_limit = 10485760 WHERE id = 'chat-attachments';

DROP POLICY IF EXISTS chat_attachments_participant_delete ON storage.objects;
CREATE POLICY chat_attachments_participant_delete
  ON storage.objects FOR DELETE TO authenticated
  USING (
    bucket_id = 'chat-attachments'
    AND EXISTS (
      SELECT 1 FROM public.direct_conversations c
      WHERE c.id::text = (storage.foldername(name))[1]
        AND (auth.uid() = c.user_a OR auth.uid() = c.user_b)
    )
  );

CREATE OR REPLACE FUNCTION public.ack_direct_message(message_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, storage, pg_temp
AS $$
DECLARE
  msg public.direct_messages%ROWTYPE;
  me uuid := auth.uid();
BEGIN
  IF me IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  SELECT dm.* INTO msg FROM public.direct_messages dm WHERE dm.id = message_id FOR UPDATE;
  IF NOT FOUND THEN RETURN true; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.direct_conversations c
    WHERE c.id = msg.conversation_id
      AND ((c.user_a = me AND msg.sender_id = c.user_b)
        OR (c.user_b = me AND msg.sender_id = c.user_a))
  ) THEN RAISE EXCEPTION 'Only the recipient may acknowledge this message'; END IF;
  IF msg.attachment_path IS NOT NULL AND EXISTS (
    SELECT 1 FROM storage.objects o
    WHERE o.bucket_id = 'chat-attachments' AND o.name = msg.attachment_path
  ) THEN
    RAISE EXCEPTION 'Attachment must be saved locally and removed from relay before acknowledging';
  END IF;
  DELETE FROM public.direct_messages WHERE id = message_id;
  RETURN true;
END;
$$;
REVOKE ALL ON FUNCTION public.ack_direct_message(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.ack_direct_message(uuid) TO authenticated;

-- Extend the profile search/conversation RPCs with a cache-busting avatar version.
DROP FUNCTION IF EXISTS public.search_profiles(text);
CREATE OR REPLACE FUNCTION public.search_profiles(search_query text)
RETURNS TABLE(id uuid, username text, display_name text, avatar_path text, bio text, avatar_updated_at timestamptz)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, auth, pg_temp
AS $$
DECLARE q text := lower(trim(COALESCE(search_query, '')));
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF char_length(q) < 2 THEN RETURN; END IF;
  RETURN QUERY
    SELECT p.id, p.username, p.display_name, p.avatar_path, p.bio, p.avatar_updated_at
    FROM public.profiles p
    WHERE p.id <> auth.uid() AND p.username IS NOT NULL
      AND lower(p.username) LIKE '%' || replace(replace(replace(q, E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_') || '%' ESCAPE E'\\'
    ORDER BY lower(p.username) LIMIT 25;
END;
$$;

DROP FUNCTION IF EXISTS public.list_direct_conversations();
CREATE FUNCTION public.list_direct_conversations()
RETURNS TABLE(
  conversation_id uuid, partner_id uuid, partner_username text,
  partner_display_name text, partner_avatar_path text, last_body text,
  last_attachment_name text, last_message_at timestamptz, partner_avatar_updated_at timestamptz
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, auth, pg_temp
AS $$
  SELECT c.id, p.id, p.username, p.display_name, p.avatar_path,
         m.body, m.attachment_name, COALESCE(m.created_at, c.created_at), p.avatar_updated_at
  FROM public.direct_conversations c
  JOIN public.profiles p ON p.id = CASE WHEN c.user_a = auth.uid() THEN c.user_b ELSE c.user_a END
  LEFT JOIN LATERAL (
    SELECT dm.body, dm.attachment_name, dm.created_at
    FROM public.direct_messages dm WHERE dm.conversation_id = c.id
    ORDER BY dm.created_at DESC LIMIT 1
  ) m ON true
  WHERE auth.uid() = c.user_a OR auth.uid() = c.user_b
  ORDER BY COALESCE(m.created_at, c.created_at) DESC LIMIT 100;
$$;
REVOKE ALL ON FUNCTION public.list_direct_conversations() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.list_direct_conversations() TO authenticated;

-- The cleanup Edge Function only deletes expired rows/files; it exposes no user-controlled paths.
CREATE EXTENSION IF NOT EXISTS pg_cron WITH SCHEMA pg_catalog;
CREATE EXTENSION IF NOT EXISTS pg_net WITH SCHEMA extensions;
SELECT cron.unschedule(jobid) FROM cron.job WHERE jobname = 'warungft-chat-relay-cleanup';
SELECT cron.schedule(
  'warungft-chat-relay-cleanup', '23 3 * * *',
  $$SELECT net.http_post(
    url := 'https://oyqsiluiisomctsfuciz.supabase.co/functions/v1/cleanup-chat-relay',
    headers := '{"Content-Type":"application/json"}'::jsonb,
    body := '{}'::jsonb
  );$$
);
