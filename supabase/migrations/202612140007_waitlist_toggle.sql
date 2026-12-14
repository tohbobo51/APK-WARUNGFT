-- Admin dapat menyalakan atau mematikan daftar cadangan setelah sesi dibuat.
-- Saat dimatikan, antrean yang sudah ada tetap tersimpan tetapi tidak naik otomatis.
create or replace function public.set_session_waitlist(p_session uuid, p_enabled boolean)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare s public.tournament_sessions%rowtype;
begin
  select * into s from public.tournament_sessions where id = p_session for update;
  if not found or auth.uid() is null or not private.session_admin(s.group_id, auth.uid()) then
    raise exception 'Hanya owner/admin yang dapat mengubah daftar cadangan';
  end if;
  if s.status in ('finished', 'cancelled') then raise exception 'Sesi sudah ditutup'; end if;
  if p_enabled is null or s.waitlist_enabled = p_enabled then return; end if;
  update public.tournament_sessions set waitlist_enabled = p_enabled, updated_at = now() where id = s.id;
  perform private.audit_session(s.id, case when p_enabled then 'waitlist_on' else 'waitlist_off' end, 'session', s.id);
  perform private.post_session_bot(s.id, case when p_enabled then 'Daftar cadangan dibuka.' else 'Daftar cadangan ditutup.' end);
  if p_enabled then
    perform private.promote_waitlist(s.id);
    perform private.refresh_session_status(s.id);
  end if;
end $$;
revoke all on function public.set_session_waitlist(uuid, boolean) from public, anon;
grant execute on function public.set_session_waitlist(uuid, boolean) to authenticated;
