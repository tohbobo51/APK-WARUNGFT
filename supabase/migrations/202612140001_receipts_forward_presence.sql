-- 202612140001 — Read receipts, group message extras, reactions, presence privacy.
-- Additive only: existing functions are not replaced.

-- ============================================================================
-- message_receipts: delivery/read ledger that survives relay deletion.
-- The table already exists on the live database; these statements are
-- idempotent and only add what is missing.
-- ============================================================================

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'message_receipts') THEN
    CREATE TABLE public.message_receipts (
      message_id uuid NOT NULL,
      scope text NOT NULL,
      chat_id uuid NOT NULL,
      sender_id uuid,
      recipient_id uuid NOT NULL,
      delivered_at timestamptz,
      read_at timestamptz,
      created_at timestamptz NOT NULL DEFAULT now(),
      CONSTRAINT message_receipts_pkey PRIMARY KEY (message_id, recipient_id)
    );
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_indexes i
    JOIN pg_class c ON c.oid = i.indexrelid
    JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attname = 'recipient_id'
    WHERE i.schemaname = 'public' AND i.tablename = 'message_receipts'
      AND i.indexdef LIKE '%message_id%' AND i.indexdef LIKE '%recipient_id%'
  ) THEN
    CREATE UNIQUE INDEX message_receipts_message_recipient_idx
      ON public.message_receipts (message_id, recipient_id);
  END IF;
END $$;

ALTER TABLE public.message_receipts ENABLE ROW LEVEL SECURITY;

-- Tanda terima hanya ditulis oleh fungsi server; klien cukup membaca.
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public' AND tablename='message_receipts' AND cmd='SELECT') THEN
    CREATE POLICY message_receipts_read ON public.message_receipts
      FOR SELECT TO authenticated USING (sender_id = auth.uid() OR recipient_id = auth.uid());
  END IF;
END $$;
GRANT SELECT ON public.message_receipts TO authenticated;

-- Legacy schemas may not expose the forward marker to the client yet.
GRANT SELECT (is_forwarded) ON public.direct_messages TO authenticated;

-- ============================================================================
-- Direct chat: mark-read RPC called only when the chat screen is opened.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.mark_direct_chat_read(p_conversation uuid, p_messages uuid[])
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE me uuid := auth.uid(); inserted integer := 0;
BEGIN
  IF me IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.direct_conversations c
    WHERE c.id = p_conversation AND (c.user_a = me OR c.user_b = me)
  ) THEN RAISE EXCEPTION 'Not a participant of this conversation'; END IF;

  UPDATE public.message_receipts r
     SET read_at = now(), delivered_at = COALESCE(r.delivered_at, now())
   WHERE r.chat_id = p_conversation
     AND r.recipient_id = me
     AND r.message_id = ANY(p_messages)
     AND r.read_at IS NULL;
  GET DIAGNOSTICS inserted = ROW_COUNT;

  INSERT INTO public.message_receipts (message_id, scope, chat_id, sender_id, recipient_id, delivered_at, read_at)
  SELECT m.id, 'direct', p_conversation, m.sender_id, me, now(), now()
  FROM public.direct_messages m
  WHERE m.conversation_id = p_conversation
    AND m.id = ANY(p_messages)
    AND m.sender_id <> me
  ON CONFLICT (message_id, recipient_id) DO UPDATE
    SET read_at = now(), delivered_at = COALESCE(public.message_receipts.delivered_at, now())
    WHERE public.message_receipts.read_at IS NULL;

  RETURN inserted;
END $$;
REVOKE ALL ON FUNCTION public.mark_direct_chat_read(uuid, uuid[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mark_direct_chat_read(uuid, uuid[]) TO authenticated;

-- Sender-side view of receipts for one conversation (blue ticks & info pesan).
CREATE OR REPLACE FUNCTION public.list_direct_receipts(p_conversation uuid)
RETURNS TABLE(message_id uuid, delivered_at timestamptz, read_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE me uuid := auth.uid();
BEGIN
  IF me IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.direct_conversations c
    WHERE c.id = p_conversation AND (c.user_a = me OR c.user_b = me)
  ) THEN RAISE EXCEPTION 'Not a participant of this conversation'; END IF;
  RETURN QUERY
    SELECT r.message_id, r.delivered_at, r.read_at
    FROM public.message_receipts r
    WHERE r.chat_id = p_conversation
      AND r.scope = 'direct'
      AND r.sender_id = me
      AND NOT private.is_blocked_pair(r.recipient_id, me);
END $$;
REVOKE ALL ON FUNCTION public.list_direct_receipts(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_direct_receipts(uuid) TO authenticated;

-- ============================================================================
-- Group chat: read receipts for "read by all members" blue ticks.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.mark_group_chat_read(p_group uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE me uuid := auth.uid();
BEGIN
  IF me IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.group_memberships m WHERE m.group_id = p_group AND m.user_id = me
  ) THEN RAISE EXCEPTION 'Group membership required'; END IF;

  INSERT INTO public.message_receipts (message_id, scope, chat_id, sender_id, recipient_id, delivered_at, read_at)
  SELECT m.id, 'group', p_group, m.sender_id, me, now(), now()
  FROM public.group_messages m
  WHERE m.group_id = p_group
    AND m.sender_id IS NOT NULL
    AND m.sender_id <> me
  ORDER BY m.created_at DESC
  LIMIT 200
  ON CONFLICT (message_id, recipient_id) DO UPDATE
    SET read_at = now(), delivered_at = COALESCE(public.message_receipts.delivered_at, now())
    WHERE public.message_receipts.read_at IS NULL;
END $$;
REVOKE ALL ON FUNCTION public.mark_group_chat_read(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mark_group_chat_read(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.list_group_receipts(p_group uuid)
RETURNS TABLE(message_id uuid, delivered_at timestamptz, read_at timestamptz, recipient_id uuid)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE me uuid := auth.uid();
BEGIN
  IF me IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.group_memberships m WHERE m.group_id = p_group AND m.user_id = me
  ) THEN RAISE EXCEPTION 'Group membership required'; END IF;
  RETURN QUERY
    SELECT r.message_id, r.delivered_at, r.read_at, r.recipient_id
    FROM public.message_receipts r
    WHERE r.chat_id = p_group
      AND r.scope = 'group'
      AND r.sender_id = me
      AND NOT private.is_blocked_pair(r.recipient_id, me);
END $$;
REVOKE ALL ON FUNCTION public.list_group_receipts(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_group_receipts(uuid) TO authenticated;

-- ============================================================================
-- Group message metadata: reply, forward flag, soft delete.
-- ============================================================================

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='group_messages' AND column_name='reply_to') THEN
    ALTER TABLE public.group_messages ADD COLUMN reply_to uuid;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='group_messages' AND column_name='deleted_at') THEN
    ALTER TABLE public.group_messages ADD COLUMN deleted_at timestamptz;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='group_messages' AND column_name='is_forwarded') THEN
    ALTER TABLE public.group_messages ADD COLUMN is_forwarded boolean NOT NULL DEFAULT false;
  END IF;
END $$;

GRANT SELECT (reply_to, deleted_at, is_forwarded) ON public.group_messages TO authenticated;

-- Pesan yang dihapus tidak lagi punya isi maupun lampiran.
ALTER TABLE public.group_messages DROP CONSTRAINT IF EXISTS group_messages_body_or_file;
ALTER TABLE public.group_messages ADD CONSTRAINT group_messages_body_or_file CHECK (
  deleted_at IS NOT NULL
  OR (body IS NOT NULL AND char_length(trim(body)) BETWEEN 1 AND 10000)
  OR attachment_path IS NOT NULL
);

CREATE OR REPLACE FUNCTION public.set_group_message_reply(p_message uuid, p_reply_to uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE me uuid := auth.uid();
BEGIN
  IF me IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  UPDATE public.group_messages m
     SET reply_to = p_reply_to
   WHERE m.id = p_message AND m.sender_id = me
     AND (p_reply_to IS NULL OR EXISTS (
       SELECT 1 FROM public.group_messages t WHERE t.id = p_reply_to AND t.group_id = m.group_id
     ));
  IF NOT FOUND THEN RAISE EXCEPTION 'Only the sender may set the reply target'; END IF;
END $$;
REVOKE ALL ON FUNCTION public.set_group_message_reply(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_group_message_reply(uuid, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.flag_group_message_forwarded(p_message uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE me uuid := auth.uid();
BEGIN
  IF me IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  UPDATE public.group_messages m SET is_forwarded = true
   WHERE m.id = p_message AND m.sender_id = me;
  IF NOT FOUND THEN RAISE EXCEPTION 'Only the sender may mark a forward'; END IF;
END $$;
REVOKE ALL ON FUNCTION public.flag_group_message_forwarded(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.flag_group_message_forwarded(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.delete_group_message(p_message uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, pg_temp
AS $$
DECLARE me uuid := auth.uid(); g uuid; sender uuid; path text;
BEGIN
  IF me IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  SELECT m.group_id, m.sender_id, m.attachment_path INTO g, sender, path
    FROM public.group_messages m WHERE m.id = p_message;
  IF g IS NULL THEN RAISE EXCEPTION 'Message not found'; END IF;
  -- COALESCE/IS DISTINCT: pesan Bot (tanpa pengirim) dan bukan anggota harus tetap ditolak.
  IF sender IS DISTINCT FROM me AND COALESCE(public.group_role(g, me), '') NOT IN ('owner','admin','moderator')
     AND NOT COALESCE(public.group_is_global_admin(me), false) THEN
    RAISE EXCEPTION 'Only the sender or a group admin may delete this message';
  END IF;
  IF path IS NOT NULL THEN
    INSERT INTO public.group_storage_deletion_queue (attachment_path) VALUES (path) ON CONFLICT DO NOTHING;
  END IF;
  UPDATE public.group_messages m
     SET body = NULL, attachment_path = NULL, attachment_name = NULL,
         attachment_mime = NULL, attachment_size = NULL, deleted_at = now()
   WHERE m.id = p_message;
  PERFORM public.group_audit(g, 'message_delete', sender, jsonb_build_object('message', p_message));
END $$;
REVOKE ALL ON FUNCTION public.delete_group_message(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_group_message(uuid) TO authenticated;

-- ============================================================================
-- Group message reactions (emoji) with member-only access.
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.group_message_reactions (
  message_id uuid NOT NULL REFERENCES public.group_messages(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  emoji text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (message_id, user_id, emoji)
);

ALTER TABLE public.group_message_reactions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS group_reaction_member_read ON public.group_message_reactions;
CREATE POLICY group_reaction_member_read ON public.group_message_reactions
  FOR SELECT TO authenticated USING (
    EXISTS (
      SELECT 1 FROM public.group_messages m
      JOIN public.group_memberships g ON g.group_id = m.group_id AND g.user_id = auth.uid()
      WHERE m.id = message_id
    )
  );

DROP POLICY IF EXISTS group_reaction_member_insert ON public.group_message_reactions;
CREATE POLICY group_reaction_member_insert ON public.group_message_reactions
  FOR INSERT TO authenticated WITH CHECK (
    user_id = auth.uid() AND EXISTS (
      SELECT 1 FROM public.group_messages m
      JOIN public.group_memberships g ON g.group_id = m.group_id AND g.user_id = auth.uid()
      WHERE m.id = message_id
    )
  );

DROP POLICY IF EXISTS group_reaction_member_delete ON public.group_message_reactions;
CREATE POLICY group_reaction_member_delete ON public.group_message_reactions
  FOR DELETE TO authenticated USING (user_id = auth.uid());

GRANT SELECT, INSERT, DELETE ON public.group_message_reactions TO authenticated;

-- ============================================================================
-- Presence privacy: hide online / typing status per profile.
-- ============================================================================

ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS presence_hidden boolean NOT NULL DEFAULT false;
GRANT SELECT (presence_hidden), UPDATE (presence_hidden) ON public.profiles TO authenticated;
