-- Tutup sesi (selesai/batal), satu sesi AKTIF per grup, dan tombol daftar cadangan saat slot penuh.
alter table public.tournament_sessions drop constraint if exists tournament_sessions_group_id_key;
create unique index if not exists tournament_sessions_one_active_per_group
  on public.tournament_sessions (group_id) where status in ('open', 'full', 'running');

alter table public.group_message_actions drop constraint if exists group_message_actions_action_key_check;
alter table public.group_message_actions add constraint group_message_actions_action_key_check
  check (action_key in ('set_schedule', 'fill_room', 'open_requests', 'copy_room', 'checkin', 'report_result', 'open_reports', 'join_waitlist'));

create or replace function private.refresh_session_status(p_session uuid)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare s public.tournament_sessions%rowtype; n integer;
begin
  select * into s from public.tournament_sessions where id = p_session for update;
  if not found or s.status not in ('open', 'full') then return; end if;
  n := private.accepted_count(s.id);
  if n >= s.capacity and s.status = 'open' then
    update public.tournament_sessions set status = 'full', updated_at = now() where id = s.id;
    perform private.post_session_bot(s.id,
      'Slot penuh (' || n || '/' || s.capacity || E').\n\nAturan sesi:\n' || coalesce(nullif(s.rules, ''), 'Ikuti arahan admin.')
      || case when s.waitlist_enabled then E'\n\nPendaftar tambahan masuk daftar cadangan.' else '' end,
      case when s.waitlist_enabled
        then jsonb_build_array(jsonb_build_object('key', 'join_waitlist', 'label', 'Daftar cadangan', 'audience', 'member'))
        else '[]'::jsonb end);
  elsif n < s.capacity and s.status = 'full' then
    update public.tournament_sessions set status = 'open', updated_at = now() where id = s.id;
  end if;
end $$;

create or replace function public.close_session(p_session uuid, p_status text)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare s public.tournament_sessions%rowtype;
begin
  select * into s from public.tournament_sessions where id = p_session for update;
  if not found or auth.uid() is null or not private.session_admin(s.group_id, auth.uid()) then
    raise exception 'Hanya owner/admin yang dapat menutup sesi';
  end if;
  if p_status not in ('finished', 'cancelled') then raise exception 'Status tidak valid'; end if;
  if s.status in ('finished', 'cancelled') then raise exception 'Sesi sudah ditutup'; end if;
  update public.tournament_sessions set status = p_status, updated_at = now() where id = s.id;
  -- Sembunyikan tombol yang tidak berlaku lagi. Laporan dan antrean tetap bisa dibuka.
  update public.group_message_actions set expires_at = now()
   where session_id = s.id and action_key in ('set_schedule', 'fill_room', 'checkin', 'copy_room', 'join_waitlist');
  perform private.audit_session(s.id, 'close_' || p_status, 'session', s.id);
  perform private.post_session_bot(s.id,
    'Sesi "' || s.title || '" ' || case when p_status = 'finished' then 'sudah selesai.' else 'dibatalkan.' end);
end $$;
revoke all on function public.close_session(uuid, text) from public, anon;
grant execute on function public.close_session(uuid, text) to authenticated;

-- Pendaftaran pada sesi yang sudah ditutup tidak bisa dibatalkan (peserta tidak ikut keluar grup).
create or replace function private.block_closed_withdraw()
returns trigger language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  if new.status = 'withdrawn' and old.status <> 'withdrawn' and new.session_id is not null
     and exists (select 1 from public.tournament_sessions s where s.id = new.session_id and s.status in ('finished', 'cancelled')) then
    raise exception 'Sesi sudah ditutup';
  end if;
  return new;
end $$;
drop trigger if exists tournament_reg_block_closed_withdraw on public.tournament_registration_requests;
create trigger tournament_reg_block_closed_withdraw before update on public.tournament_registration_requests
  for each row execute function private.block_closed_withdraw();
