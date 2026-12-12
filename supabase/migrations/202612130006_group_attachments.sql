-- Private group attachments with server-enforced membership and configured media limits.
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'group-attachments', 'group-attachments', false, 104857600,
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
  file_size_limit = 104857600,
  allowed_mime_types = EXCLUDED.allowed_mime_types;

CREATE TABLE IF NOT EXISTS public.group_storage_deletion_queue (
  attachment_path text PRIMARY KEY,
  queued_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.group_storage_deletion_queue ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.group_storage_deletion_queue FROM PUBLIC,anon,authenticated;
GRANT ALL ON public.group_storage_deletion_queue TO service_role;

CREATE OR REPLACE FUNCTION public.get_group_media_limit()
RETURNS bigint LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
  SELECT media_limit_bytes FROM public.group_app_settings WHERE singleton
$$;
REVOKE ALL ON FUNCTION public.get_group_media_limit() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_group_media_limit() TO authenticated;

DROP POLICY IF EXISTS group_attachments_member_read ON storage.objects;
CREATE POLICY group_attachments_member_read ON storage.objects
FOR SELECT TO authenticated USING (
  bucket_id = 'group-attachments'
  AND EXISTS (
    SELECT 1 FROM public.group_messages gm
    JOIN public.chat_groups g ON g.id=gm.group_id
    JOIN public.group_memberships m ON m.group_id=gm.group_id AND m.user_id=auth.uid()
    WHERE gm.attachment_path=storage.objects.name
      AND g.deleted_at IS NULL
  )
);

DROP POLICY IF EXISTS group_attachments_member_insert ON storage.objects;
CREATE POLICY group_attachments_member_insert ON storage.objects
FOR INSERT TO authenticated WITH CHECK (
  bucket_id = 'group-attachments'
  AND (storage.foldername(storage.objects.name))[1] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  AND (storage.foldername(storage.objects.name))[2] = auth.uid()::text
  AND EXISTS (
    SELECT 1 FROM public.group_memberships m
    JOIN public.chat_groups g ON g.id=m.group_id
    WHERE m.group_id::text=(storage.foldername(storage.objects.name))[1]
      AND m.user_id=auth.uid() AND g.deleted_at IS NULL AND g.archived_at IS NULL
      AND COALESCE((storage.objects.metadata->>'size')::bigint,0) BETWEEN 1 AND public.get_group_media_limit()
  )
);

-- Clients may clean up only their own just-uploaded object if no message references it.
-- Retention and group-deletion removal use the service-role cleanup function instead.
DROP POLICY IF EXISTS group_attachments_uploader_orphan_delete ON storage.objects;
CREATE POLICY group_attachments_uploader_orphan_delete ON storage.objects
FOR DELETE TO authenticated USING (
  bucket_id = 'group-attachments'
  AND (storage.foldername(storage.objects.name))[2] = auth.uid()::text
  AND EXISTS (
    SELECT 1 FROM public.group_memberships m
    JOIN public.chat_groups g ON g.id=m.group_id
    WHERE m.group_id::text=(storage.foldername(storage.objects.name))[1] AND m.user_id=auth.uid()
      AND g.deleted_at IS NULL AND g.archived_at IS NULL
  )
  AND NOT EXISTS (SELECT 1 FROM public.group_messages gm WHERE gm.attachment_path=storage.objects.name)
);

CREATE OR REPLACE FUNCTION public.send_group_message(
  p_group uuid,p_body text DEFAULT NULL,p_attachment_path text DEFAULT NULL,
  p_attachment_name text DEFAULT NULL,p_attachment_mime text DEFAULT NULL,p_attachment_size bigint DEFAULT NULL
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,storage,pg_temp AS $$
DECLARE me uuid:=auth.uid(); g public.chat_groups%ROWTYPE; mid uuid; lim bigint; actual_size bigint;
BEGIN
 IF me IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
 SELECT * INTO g FROM public.chat_groups WHERE id=p_group AND deleted_at IS NULL AND archived_at IS NULL;
 IF NOT FOUND OR NOT EXISTS(SELECT 1 FROM public.group_memberships WHERE group_id=p_group AND user_id=me) THEN RAISE EXCEPTION 'Group membership required'; END IF;
 IF EXISTS(SELECT 1 FROM public.group_bans WHERE group_id=p_group AND user_id=me) THEN RAISE EXCEPTION 'Banned from group'; END IF;
 IF g.chat_locked OR (g.lock_at IS NOT NULL AND now()>=g.lock_at) OR (g.unlock_at IS NOT NULL AND now()>=g.unlock_at AND g.chat_locked) THEN RAISE EXCEPTION 'Group chat is locked'; END IF;
 IF g.announcement_only AND public.group_role(p_group,me) NOT IN ('owner','admin','moderator') AND NOT public.group_is_global_admin(me) THEN RAISE EXCEPTION 'Announcement-only mode'; END IF;
 IF g.slow_mode_seconds>0 AND EXISTS(SELECT 1 FROM public.group_memberships WHERE group_id=p_group AND user_id=me AND last_message_at>now()-make_interval(secs=>g.slow_mode_seconds)) THEN RAISE EXCEPTION 'Slow mode active'; END IF;
 IF EXISTS(SELECT 1 FROM public.user_blocks b JOIN public.group_memberships m ON m.group_id=p_group WHERE (b.blocker_id=me AND b.blocked_id=m.user_id) OR (b.blocker_id=m.user_id AND b.blocked_id=me)) THEN RAISE EXCEPTION 'Group unavailable'; END IF;
 SELECT media_limit_bytes INTO lim FROM public.group_app_settings WHERE singleton;
 IF p_attachment_path IS NULL THEN
   IF p_attachment_name IS NOT NULL OR p_attachment_mime IS NOT NULL OR p_attachment_size IS NOT NULL THEN RAISE EXCEPTION 'Incomplete attachment metadata'; END IF;
 ELSE
   IF p_attachment_name IS NULL OR char_length(p_attachment_name) NOT BETWEEN 1 AND 255
      OR p_attachment_mime IS NULL OR char_length(p_attachment_mime)>255
      OR p_attachment_size IS NULL OR p_attachment_size NOT BETWEEN 1 AND lim
      OR (storage.foldername(p_attachment_path))[1]<>p_group::text
      OR (storage.foldername(p_attachment_path))[2]<>me::text THEN
     RAISE EXCEPTION 'Invalid attachment or attachment exceeds configured media limit';
   END IF;
   SELECT (o.metadata->>'size')::bigint INTO actual_size FROM storage.objects o
     WHERE o.bucket_id='group-attachments' AND o.name=p_attachment_path;
   IF actual_size IS NULL OR actual_size<>p_attachment_size OR actual_size>lim THEN RAISE EXCEPTION 'Uploaded attachment unavailable or size mismatch'; END IF;
 END IF;
 INSERT INTO public.group_messages(group_id,sender_id,body,attachment_path,attachment_name,attachment_mime,attachment_size)
 VALUES(p_group,me,NULLIF(trim(p_body),''),p_attachment_path,p_attachment_name,p_attachment_mime,p_attachment_size) RETURNING id INTO mid;
 UPDATE public.group_memberships SET last_message_at=now() WHERE group_id=p_group AND user_id=me;
 RETURN mid;
END $$;
REVOKE ALL ON FUNCTION public.send_group_message(uuid,text,text,text,text,bigint) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.send_group_message(uuid,text,text,text,text,bigint) TO authenticated;

-- A deleted group is soft-deleted for auditability; queue its objects before marking it.
CREATE OR REPLACE FUNCTION public.archive_chat_group(p_group uuid,p_delete boolean DEFAULT false)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,auth,pg_temp AS $$
DECLARE me uuid:=auth.uid();
BEGIN
 IF me IS NULL OR NOT (public.group_role(p_group,me)='owner' OR public.group_is_global_admin(me)) THEN RAISE EXCEPTION 'Only group owner or global admin may archive/delete'; END IF;
 IF p_delete THEN
   INSERT INTO public.group_storage_deletion_queue(attachment_path)
   SELECT attachment_path FROM public.group_messages WHERE group_id=p_group AND attachment_path IS NOT NULL
   ON CONFLICT (attachment_path) DO NOTHING;
 END IF;
 UPDATE public.chat_groups SET archived_at=COALESCE(archived_at,now()),deleted_at=CASE WHEN p_delete THEN COALESCE(deleted_at,now()) ELSE deleted_at END,updated_at=now()
 WHERE id=p_group AND deleted_at IS NULL;
 IF NOT FOUND THEN RAISE EXCEPTION 'Group not found'; END IF;
 PERFORM public.group_audit(p_group,CASE WHEN p_delete THEN 'delete' ELSE 'archive' END);
END $$;
REVOKE ALL ON FUNCTION public.archive_chat_group(uuid,boolean) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.archive_chat_group(uuid,boolean) TO authenticated;
