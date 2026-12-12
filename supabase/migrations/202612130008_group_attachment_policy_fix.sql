-- Fix correlated references in the group attachment policies.
-- Without qualification, `name` inside the EXISTS subquery resolves to chat_groups.name,
-- not the target storage.objects.name, which rejects valid member uploads/deletes.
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
      AND m.user_id=auth.uid()
      AND g.deleted_at IS NULL
      AND g.archived_at IS NULL
      AND COALESCE((storage.objects.metadata->>'size')::bigint,0)
          BETWEEN 1 AND public.get_group_media_limit()
  )
);

DROP POLICY IF EXISTS group_attachments_uploader_orphan_delete ON storage.objects;
CREATE POLICY group_attachments_uploader_orphan_delete ON storage.objects
FOR DELETE TO authenticated USING (
  bucket_id = 'group-attachments'
  AND (storage.foldername(storage.objects.name))[2] = auth.uid()::text
  AND EXISTS (
    SELECT 1 FROM public.group_memberships m
    JOIN public.chat_groups g ON g.id=m.group_id
    WHERE m.group_id::text=(storage.foldername(storage.objects.name))[1]
      AND m.user_id=auth.uid()
      AND g.deleted_at IS NULL
      AND g.archived_at IS NULL
  )
  AND NOT EXISTS (
    SELECT 1 FROM public.group_messages gm
    WHERE gm.attachment_path=storage.objects.name
  )
);
