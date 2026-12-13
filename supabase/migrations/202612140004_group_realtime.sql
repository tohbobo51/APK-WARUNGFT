-- Obrolan grup diperbarui langsung: pesan dan reaksi ikut publikasi realtime.
-- RLS tetap menentukan baris mana yang boleh diterima tiap anggota.
do $$
declare t text;
begin
  foreach t in array array['group_messages', 'group_message_reactions'] loop
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t
    ) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end $$;
