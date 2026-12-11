-- Username cooldown, user search and private direct messages/attachments.
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS username_changed_at timestamptz;

CREATE UNIQUE INDEX IF NOT EXISTS profiles_username_lower_unique
  ON public.profiles (lower(username))
  WHERE username IS NOT NULL;

CREATE OR REPLACE FUNCTION public.enforce_username_weekly_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'UPDATE'
     AND NEW.username_changed_at IS DISTINCT FROM OLD.username_changed_at
     AND NEW.username IS NOT DISTINCT FROM OLD.username THEN
    RAISE EXCEPTION 'USERNAME_COOLDOWN: The username change timestamp is server managed.'
      USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'UPDATE' AND NEW.username IS DISTINCT FROM OLD.username THEN
    IF OLD.username_changed_at IS NOT NULL
       AND now() < OLD.username_changed_at + interval '7 days' THEN
      RAISE EXCEPTION 'USERNAME_COOLDOWN: Username hanya dapat diubah sekali setiap 7 hari.'
        USING ERRCODE = 'P0001';
    END IF;
    NEW.username_changed_at := now();
  ELSIF TG_OP = 'INSERT' AND NEW.username IS NOT NULL THEN
    NEW.username_changed_at := COALESCE(NEW.username_changed_at, now());
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS profiles_username_weekly_change ON public.profiles;
CREATE TRIGGER profiles_username_weekly_change
  BEFORE INSERT OR UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.enforce_username_weekly_change();

CREATE OR REPLACE FUNCTION public.search_profiles(search_query text)
RETURNS TABLE(id uuid, username text, display_name text, avatar_path text, bio text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE
  q text := lower(trim(COALESCE(search_query, '')));
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;
  IF char_length(q) < 2 THEN
    RETURN;
  END IF;
  RETURN QUERY
    SELECT p.id, p.username, p.display_name, p.avatar_path, p.bio
    FROM public.profiles AS p
    WHERE p.id <> auth.uid()
      AND p.username IS NOT NULL
      AND lower(p.username) LIKE '%' || replace(replace(replace(q, E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_') || '%' ESCAPE E'\\'
    ORDER BY lower(p.username)
    LIMIT 25;
END;
$$;
REVOKE ALL ON FUNCTION public.search_profiles(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.search_profiles(text) TO authenticated;

CREATE TABLE IF NOT EXISTS public.direct_conversations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_a uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  user_b uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT direct_conversations_distinct_users CHECK (user_a <> user_b),
  CONSTRAINT direct_conversations_ordered_users CHECK (user_a < user_b),
  CONSTRAINT direct_conversations_pair_unique UNIQUE (user_a, user_b)
);

CREATE TABLE IF NOT EXISTS public.direct_messages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  conversation_id uuid NOT NULL REFERENCES public.direct_conversations(id) ON DELETE CASCADE,
  sender_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  body text,
  attachment_path text,
  attachment_name text,
  attachment_mime text,
  attachment_size bigint,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT direct_messages_body_or_file CHECK (
    (body IS NOT NULL AND char_length(trim(body)) > 0) OR attachment_path IS NOT NULL
  ),
  CONSTRAINT direct_messages_body_size CHECK (body IS NULL OR char_length(body) <= 10000),
  CONSTRAINT direct_messages_attachment_metadata CHECK (
    (attachment_path IS NULL AND attachment_name IS NULL AND attachment_mime IS NULL AND attachment_size IS NULL)
    OR
    (attachment_path IS NOT NULL AND attachment_name IS NOT NULL AND attachment_mime IS NOT NULL
      AND attachment_size BETWEEN 1 AND 20971520)
  )
);

CREATE INDEX IF NOT EXISTS direct_messages_conversation_created_idx
  ON public.direct_messages (conversation_id, created_at DESC);
ALTER TABLE public.direct_conversations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.direct_messages ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS direct_conversations_participant_read ON public.direct_conversations;
CREATE POLICY direct_conversations_participant_read
  ON public.direct_conversations FOR SELECT TO authenticated
  USING (auth.uid() = user_a OR auth.uid() = user_b);

DROP POLICY IF EXISTS direct_messages_participant_read ON public.direct_messages;
CREATE POLICY direct_messages_participant_read
  ON public.direct_messages FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.direct_conversations c
    WHERE c.id = conversation_id AND (auth.uid() = c.user_a OR auth.uid() = c.user_b)
  ));

DROP POLICY IF EXISTS direct_messages_participant_send ON public.direct_messages;
CREATE POLICY direct_messages_participant_send
  ON public.direct_messages FOR INSERT TO authenticated
  WITH CHECK (
    sender_id = auth.uid()
    AND EXISTS (
      SELECT 1 FROM public.direct_conversations c
      WHERE c.id = conversation_id AND (auth.uid() = c.user_a OR auth.uid() = c.user_b)
    )
  );

GRANT SELECT ON public.direct_conversations TO authenticated;
GRANT SELECT, INSERT ON public.direct_messages TO authenticated;

CREATE OR REPLACE FUNCTION public.get_or_create_direct_conversation(target_user_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE
  me uuid := auth.uid();
  a uuid;
  b uuid;
  conversation_id uuid;
BEGIN
  IF me IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;
  IF target_user_id IS NULL OR target_user_id = me THEN
    RAISE EXCEPTION 'Invalid recipient';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.id = target_user_id AND p.username IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'User not found';
  END IF;
  a := LEAST(me, target_user_id);
  b := GREATEST(me, target_user_id);
  INSERT INTO public.direct_conversations(user_a, user_b)
  VALUES (a, b)
  ON CONFLICT (user_a, user_b) DO NOTHING;
  SELECT c.id INTO conversation_id
  FROM public.direct_conversations c
  WHERE c.user_a = a AND c.user_b = b;
  RETURN conversation_id;
END;
$$;
REVOKE ALL ON FUNCTION public.get_or_create_direct_conversation(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_or_create_direct_conversation(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.list_direct_conversations()
RETURNS TABLE(
  conversation_id uuid,
  partner_id uuid,
  partner_username text,
  partner_display_name text,
  partner_avatar_path text,
  last_body text,
  last_attachment_name text,
  last_message_at timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
  SELECT c.id,
         p.id,
         p.username,
         p.display_name,
         p.avatar_path,
         m.body,
         m.attachment_name,
         COALESCE(m.created_at, c.created_at)
  FROM public.direct_conversations c
  JOIN public.profiles p ON p.id = CASE WHEN c.user_a = auth.uid() THEN c.user_b ELSE c.user_a END
  LEFT JOIN LATERAL (
    SELECT dm.body, dm.attachment_name, dm.created_at
    FROM public.direct_messages dm
    WHERE dm.conversation_id = c.id
    ORDER BY dm.created_at DESC
    LIMIT 1
  ) m ON true
  WHERE auth.uid() = c.user_a OR auth.uid() = c.user_b
  ORDER BY COALESCE(m.created_at, c.created_at) DESC
  LIMIT 100;
$$;
REVOKE ALL ON FUNCTION public.list_direct_conversations() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.list_direct_conversations() TO authenticated;

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'chat-attachments', 'chat-attachments', false, 20971520,
  ARRAY[
    'image/jpeg','image/png','image/webp','image/gif','image/heic',
    'application/pdf','text/plain','application/zip','application/octet-stream',
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'application/vnd.openxmlformats-officedocument.presentationml.presentation'
  ]
)
ON CONFLICT (id) DO UPDATE SET
  public = false,
  file_size_limit = 20971520,
  allowed_mime_types = EXCLUDED.allowed_mime_types;

DROP POLICY IF EXISTS chat_attachments_participant_read ON storage.objects;
CREATE POLICY chat_attachments_participant_read
  ON storage.objects FOR SELECT TO authenticated
  USING (
    bucket_id = 'chat-attachments'
    AND EXISTS (
      SELECT 1 FROM public.direct_conversations c
      WHERE c.id::text = (storage.foldername(name))[1]
        AND (auth.uid() = c.user_a OR auth.uid() = c.user_b)
    )
  );

DROP POLICY IF EXISTS chat_attachments_participant_insert ON storage.objects;
CREATE POLICY chat_attachments_participant_insert
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'chat-attachments'
    AND EXISTS (
      SELECT 1 FROM public.direct_conversations c
      WHERE c.id::text = (storage.foldername(name))[1]
        AND (auth.uid() = c.user_a OR auth.uid() = c.user_b)
    )
  );

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime')
     AND NOT EXISTS (
       SELECT 1 FROM pg_publication_tables
       WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = 'direct_messages'
     ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.direct_messages;
  END IF;
END $$;
