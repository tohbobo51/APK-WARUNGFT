-- DM requests and message controls. Existing conversations are grandfathered as accepted.
ALTER TABLE public.direct_conversations
  ADD COLUMN IF NOT EXISTS requester_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS request_status text NOT NULL DEFAULT 'accepted'
    CHECK (request_status IN ('pending','accepted','rejected'));
CREATE INDEX IF NOT EXISTS direct_conversations_pending_b_idx
  ON public.direct_conversations(user_b, created_at DESC) WHERE request_status = 'pending';

ALTER TABLE public.direct_messages
  ADD COLUMN IF NOT EXISTS edited_at timestamptz,
  ADD COLUMN IF NOT EXISTS deleted_at timestamptz,
  ADD COLUMN IF NOT EXISTS reply_to uuid REFERENCES public.direct_messages(id) ON DELETE SET NULL;

CREATE TABLE IF NOT EXISTS public.dm_storage_deletion_queue (
  attachment_path text PRIMARY KEY,
  queued_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.dm_storage_deletion_queue ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.dm_storage_deletion_queue FROM PUBLIC,anon,authenticated;
GRANT ALL ON public.dm_storage_deletion_queue TO service_role;

CREATE TABLE IF NOT EXISTS public.direct_message_reactions (
  message_id uuid NOT NULL REFERENCES public.direct_messages(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  emoji text NOT NULL CHECK (char_length(emoji) BETWEEN 1 AND 16),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY(message_id,user_id,emoji)
);
ALTER TABLE public.direct_message_reactions ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS dm_reaction_read ON public.direct_message_reactions;
CREATE POLICY dm_reaction_read ON public.direct_message_reactions FOR SELECT TO authenticated USING (
 EXISTS (SELECT 1 FROM public.direct_messages m JOIN public.direct_conversations c ON c.id=m.conversation_id
 WHERE m.id=message_id AND (auth.uid()=c.user_a OR auth.uid()=c.user_b)));
DROP POLICY IF EXISTS dm_reaction_insert ON public.direct_message_reactions;
CREATE POLICY dm_reaction_insert ON public.direct_message_reactions FOR INSERT TO authenticated WITH CHECK (
 user_id=auth.uid() AND EXISTS (SELECT 1 FROM public.direct_messages m JOIN public.direct_conversations c ON c.id=m.conversation_id
 WHERE m.id=message_id AND (auth.uid()=c.user_a OR auth.uid()=c.user_b)));
DROP POLICY IF EXISTS dm_reaction_delete ON public.direct_message_reactions;
CREATE POLICY dm_reaction_delete ON public.direct_message_reactions FOR DELETE TO authenticated USING (user_id=auth.uid());
GRANT SELECT,INSERT,DELETE ON public.direct_message_reactions TO authenticated;

-- Replace conversation creation so the person who starts a new pair creates a request.
CREATE OR REPLACE FUNCTION public.get_or_create_direct_conversation(target_user_id uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=public,auth,pg_temp AS $$
DECLARE me uuid:=auth.uid(); a uuid; b uuid; cid uuid;
BEGIN
 IF me IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
 IF target_user_id IS NULL OR target_user_id=me OR NOT EXISTS(SELECT 1 FROM public.profiles WHERE id=target_user_id AND username IS NOT NULL) THEN RAISE EXCEPTION 'Invalid recipient'; END IF;
 a:=LEAST(me,target_user_id); b:=GREATEST(me,target_user_id);
 INSERT INTO public.direct_conversations(user_a,user_b,requester_id,request_status)
 VALUES(a,b,me,'pending') ON CONFLICT(user_a,user_b) DO NOTHING;
 SELECT id INTO cid FROM public.direct_conversations WHERE user_a=a AND user_b=b;
 RETURN cid;
END; $$;
REVOKE ALL ON FUNCTION public.get_or_create_direct_conversation(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_or_create_direct_conversation(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.respond_direct_request(target_conversation_id uuid, accept_request boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=public,auth,pg_temp AS $$
BEGIN
 UPDATE public.direct_conversations SET request_status=CASE WHEN accept_request THEN 'accepted' ELSE 'rejected' END
 WHERE id=target_conversation_id AND request_status='pending' AND requester_id<>auth.uid()
 AND (user_a=auth.uid() OR user_b=auth.uid());
 IF NOT FOUND THEN RAISE EXCEPTION 'Request unavailable'; END IF;
END; $$;
REVOKE ALL ON FUNCTION public.respond_direct_request(uuid,boolean) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.respond_direct_request(uuid,boolean) TO authenticated;

CREATE OR REPLACE FUNCTION public.edit_direct_message(target_message_id uuid,new_body text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=public,auth,pg_temp AS $$
BEGIN
 IF new_body IS NULL OR char_length(trim(new_body))=0 OR char_length(new_body)>10000 THEN RAISE EXCEPTION 'Invalid message'; END IF;
 UPDATE public.direct_messages m SET body=new_body,edited_at=now() FROM public.direct_conversations c
 WHERE m.id=target_message_id AND m.conversation_id=c.id AND m.sender_id=auth.uid() AND m.deleted_at IS NULL AND c.request_status='accepted';
 IF NOT FOUND THEN RAISE EXCEPTION 'Message unavailable'; END IF;
END; $$;
CREATE OR REPLACE FUNCTION public.delete_direct_message(target_message_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=public,auth,pg_temp AS $$
BEGIN
 UPDATE public.direct_messages m SET body='Pesan dihapus',attachment_path=NULL,attachment_name=NULL,attachment_mime=NULL,attachment_size=NULL,deleted_at=now()
 FROM public.direct_conversations c WHERE m.id=target_message_id AND m.conversation_id=c.id AND m.sender_id=auth.uid() AND m.deleted_at IS NULL;
 IF NOT FOUND THEN RAISE EXCEPTION 'Message unavailable'; END IF;
END; $$;
REVOKE ALL ON FUNCTION public.edit_direct_message(uuid,text),public.delete_direct_message(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.edit_direct_message(uuid,text),public.delete_direct_message(uuid) TO authenticated;

-- Pending requests permit only the requester to send the initial message; no messages after rejection.
DROP POLICY IF EXISTS direct_messages_participant_send ON public.direct_messages;
CREATE POLICY direct_messages_participant_send ON public.direct_messages FOR INSERT TO authenticated WITH CHECK (
 sender_id=auth.uid() AND EXISTS (SELECT 1 FROM public.direct_conversations c WHERE c.id=conversation_id
 AND (auth.uid()=c.user_a OR auth.uid()=c.user_b)
 AND (c.request_status='accepted' OR (c.request_status='pending' AND c.requester_id=auth.uid()))));
-- Hide requests and rejected conversations from ordinary lists; pending inbound requests are returned separately.
DROP POLICY IF EXISTS direct_messages_participant_read ON public.direct_messages;
CREATE POLICY direct_messages_participant_read ON public.direct_messages FOR SELECT TO authenticated USING (
  EXISTS (SELECT 1 FROM public.direct_conversations c WHERE c.id=conversation_id
    AND (auth.uid()=c.user_a OR auth.uid()=c.user_b)
    AND c.request_status IN ('accepted','pending'))
);
CREATE OR REPLACE FUNCTION public.list_direct_conversations()
RETURNS TABLE(
 conversation_id uuid,partner_id uuid,partner_username text,partner_display_name text,
 partner_avatar_path text,last_body text,last_attachment_name text,last_message_at timestamptz,
 partner_avatar_updated_at timestamptz
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=public,auth,pg_temp AS $$
 SELECT c.id,p.id,p.username,p.display_name,p.avatar_path,m.body,m.attachment_name,
        COALESCE(m.created_at,c.created_at),p.avatar_updated_at
 FROM public.direct_conversations c
 JOIN public.profiles p ON p.id=CASE WHEN c.user_a=auth.uid() THEN c.user_b ELSE c.user_a END
 LEFT JOIN LATERAL (SELECT dm.body,dm.attachment_name,dm.created_at FROM public.direct_messages dm
   WHERE dm.conversation_id=c.id ORDER BY dm.created_at DESC LIMIT 1) m ON true
 WHERE (auth.uid()=c.user_a OR auth.uid()=c.user_b)
   AND (c.request_status='accepted' OR (c.request_status='pending' AND c.requester_id=auth.uid()))
 ORDER BY COALESCE(m.created_at,c.created_at) DESC LIMIT 100
$$;
REVOKE ALL ON FUNCTION public.list_direct_conversations() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.list_direct_conversations() TO authenticated;
CREATE OR REPLACE FUNCTION public.list_direct_requests()
RETURNS TABLE(conversation_id uuid, requester_id uuid, requester_username text, requester_display_name text, requester_avatar_path text, created_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=public,auth,pg_temp AS $$
 SELECT c.id,p.id,p.username,p.display_name,p.avatar_path,c.created_at FROM public.direct_conversations c
 JOIN public.profiles p ON p.id=c.requester_id WHERE c.request_status='pending' AND c.requester_id<>auth.uid()
 AND (c.user_a=auth.uid() OR c.user_b=auth.uid()) ORDER BY c.created_at DESC LIMIT 100;
$$;
REVOKE ALL ON FUNCTION public.list_direct_requests() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.list_direct_requests() TO authenticated;
-- Per-user read/mute preferences remain device-local; no server claim is made for them.

-- Clients may read/edit message metadata through the existing participant RLS,
-- but all writes to edit/delete metadata remain exclusively through checked RPCs.
GRANT SELECT (edited_at, deleted_at, reply_to) ON public.direct_messages TO authenticated;
REVOKE UPDATE (edited_at, deleted_at, reply_to) ON public.direct_messages FROM authenticated;

-- Reaction writes are available only after acceptance; a pending requester cannot
-- use reaction rows as a second channel to communicate before approval.
DROP POLICY IF EXISTS dm_reaction_insert ON public.direct_message_reactions;
CREATE POLICY dm_reaction_insert ON public.direct_message_reactions FOR INSERT TO authenticated WITH CHECK (
  user_id=auth.uid() AND EXISTS (
    SELECT 1 FROM public.direct_messages m JOIN public.direct_conversations c ON c.id=m.conversation_id
    WHERE m.id=message_id AND c.request_status='accepted'
      AND (auth.uid()=c.user_a OR auth.uid()=c.user_b)
  )
);
DROP POLICY IF EXISTS dm_reaction_read ON public.direct_message_reactions;
CREATE POLICY dm_reaction_read ON public.direct_message_reactions FOR SELECT TO authenticated USING (
  EXISTS (SELECT 1 FROM public.direct_messages m JOIN public.direct_conversations c ON c.id=m.conversation_id
    WHERE m.id=message_id AND c.request_status='accepted' AND (auth.uid()=c.user_a OR auth.uid()=c.user_b))
);
DROP POLICY IF EXISTS dm_reaction_delete ON public.direct_message_reactions;
CREATE POLICY dm_reaction_delete ON public.direct_message_reactions FOR DELETE TO authenticated USING (
  user_id=auth.uid() AND EXISTS (
    SELECT 1 FROM public.direct_messages m JOIN public.direct_conversations c ON c.id=m.conversation_id
    WHERE m.id=message_id AND c.request_status='accepted' AND (auth.uid()=c.user_a OR auth.uid()=c.user_b)
  )
);

-- Even the sender can delete a pending initial message only while that request
-- remains pending; accepted conversations retain normal sender-owned deletion.
CREATE OR REPLACE FUNCTION public.delete_direct_message(target_message_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=public,auth,pg_temp AS $$
DECLARE old_path text;
BEGIN
 SELECT m.attachment_path INTO old_path FROM public.direct_messages m
 JOIN public.direct_conversations c ON c.id=m.conversation_id
 WHERE m.id=target_message_id AND m.sender_id=auth.uid() AND m.deleted_at IS NULL
   AND (c.request_status='accepted' OR (c.request_status='pending' AND c.requester_id=auth.uid()))
 FOR UPDATE OF m;
 IF NOT FOUND THEN RAISE EXCEPTION 'Message unavailable'; END IF;
 IF old_path IS NOT NULL THEN INSERT INTO public.dm_storage_deletion_queue(attachment_path) VALUES(old_path) ON CONFLICT DO NOTHING; END IF;
 UPDATE public.direct_messages m SET body='Pesan dihapus',attachment_path=NULL,attachment_name=NULL,attachment_mime=NULL,attachment_size=NULL,deleted_at=now()
 FROM public.direct_conversations c
 WHERE m.id=target_message_id AND m.conversation_id=c.id AND m.sender_id=auth.uid() AND m.deleted_at IS NULL
   AND (c.request_status='accepted' OR (c.request_status='pending' AND c.requester_id=auth.uid()));
 IF NOT FOUND THEN RAISE EXCEPTION 'Message unavailable'; END IF;
END; $$;
REVOKE ALL ON FUNCTION public.delete_direct_message(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.delete_direct_message(uuid) TO authenticated;
