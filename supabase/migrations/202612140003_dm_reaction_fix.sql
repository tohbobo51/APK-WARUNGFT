-- Reaksi pesan pribadi tetap bisa dicabut setelah pesannya diterima (baris pesan sudah
-- dihapus dari server), dan perubahan reaksi dikirim lewat realtime.
DROP POLICY IF EXISTS dm_reaction_delete ON public.direct_message_reactions;
CREATE POLICY dm_reaction_delete ON public.direct_message_reactions FOR DELETE TO authenticated USING (
  user_id = auth.uid() AND EXISTS (SELECT 1 FROM public.direct_conversations c
    WHERE c.id = direct_message_reactions.conversation_id
    AND (auth.uid() = c.user_a OR auth.uid() = c.user_b)));

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = 'direct_message_reactions') THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.direct_message_reactions;
  END IF;
END $$;
