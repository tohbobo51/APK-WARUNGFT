-- Only the receiving participant may delete a relay attachment; the sender cannot
-- remove a file before the receiver has saved it locally.
DROP POLICY IF EXISTS chat_attachments_participant_delete ON storage.objects;
CREATE POLICY chat_attachments_participant_delete
  ON storage.objects FOR DELETE TO authenticated
  USING (
    bucket_id = 'chat-attachments'
    AND EXISTS (
      SELECT 1
      FROM public.direct_messages dm
      JOIN public.direct_conversations c ON c.id = dm.conversation_id
      WHERE dm.attachment_path = storage.objects.name
        AND dm.sender_id <> auth.uid()
        AND c.id::text = (storage.foldername(storage.objects.name))[1]
        AND (auth.uid() = c.user_a OR auth.uid() = c.user_b)
    )
  );
