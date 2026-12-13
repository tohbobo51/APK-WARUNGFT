-- Pembayaran manual lewat gambar QRIS. Status "paid" hanya diubah server:
-- sekarang oleh admin (mark_registration_paid), nanti bisa oleh webhook gateway.
alter table public.tournament_sessions add column if not exists qris_path text;
alter table public.tournament_registration_requests add column if not exists proof_path text;
alter table public.tournament_registration_requests add column if not exists proof_uploaded_at timestamptz;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('session-payments', 'session-payments', false, 5242880, array['image/jpeg','image/png','image/webp'])
on conflict (id) do nothing;

-- Path: qris/{session_id}/file  dan  proof/{registration_id}/file
create or replace function private.payment_object_readable(p_name text)
returns boolean language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select auth.uid() is not null and (
    split_part(p_name, '/', 1) = 'qris'
    or (split_part(p_name, '/', 1) = 'proof' and exists (
      select 1 from public.tournament_registration_requests r
        join public.tournament_sessions s on s.id = r.session_id
       where r.id::text = split_part(p_name, '/', 2)
         and (r.user_id = auth.uid() or private.session_admin(s.group_id, auth.uid())))));
$$;

create or replace function private.payment_object_writable(p_name text)
returns boolean language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select auth.uid() is not null and (
    (split_part(p_name, '/', 1) = 'qris' and exists (
      select 1 from public.tournament_sessions s
       where s.id::text = split_part(p_name, '/', 2) and private.session_admin(s.group_id, auth.uid())))
    or (split_part(p_name, '/', 1) = 'proof' and exists (
      select 1 from public.tournament_registration_requests r
       where r.id::text = split_part(p_name, '/', 2) and r.user_id = auth.uid()
         and r.session_id is not null and r.payment_status <> 'paid')));
$$;
revoke all on function private.payment_object_readable(text), private.payment_object_writable(text) from public, anon;
grant execute on function private.payment_object_readable(text), private.payment_object_writable(text) to authenticated;

do $$
begin
  if not exists (select 1 from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname = 'session_payments_read') then
    create policy session_payments_read on storage.objects for select to authenticated
      using (bucket_id = 'session-payments' and private.payment_object_readable(name));
  end if;
  if not exists (select 1 from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname = 'session_payments_insert') then
    create policy session_payments_insert on storage.objects for insert to authenticated
      with check (bucket_id = 'session-payments' and private.payment_object_writable(name));
  end if;
end $$;

create or replace function public.set_session_qris(p_session uuid, p_path text)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare s public.tournament_sessions%rowtype;
begin
  select * into s from public.tournament_sessions where id = p_session;
  if not found or auth.uid() is null or not private.session_admin(s.group_id, auth.uid()) then
    raise exception 'Hanya owner/admin yang dapat memasang QRIS';
  end if;
  if p_path is null or p_path not like 'qris/' || p_session::text || '/%'
     or not exists (select 1 from storage.objects where bucket_id = 'session-payments' and name = p_path) then
    raise exception 'Gambar QRIS tidak valid';
  end if;
  update public.tournament_sessions set qris_path = p_path, updated_at = now() where id = p_session;
  perform private.audit_session(p_session, 'set_qris', 'session', p_session);
end $$;

create or replace function public.submit_payment_proof(p_registration uuid, p_path text)
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare r public.tournament_registration_requests%rowtype;
begin
  select * into r from public.tournament_registration_requests where id = p_registration and user_id = auth.uid() for update;
  if not found or r.session_id is null then raise exception 'Pendaftaran tidak ditemukan'; end if;
  if r.status not in ('requested', 'waitlisted', 'accepted', 'checked_in') then raise exception 'Pendaftaran sudah tidak aktif'; end if;
  if r.payment_status = 'paid' then raise exception 'Pembayaran sudah dinyatakan lunas'; end if;
  if p_path is null or p_path not like 'proof/' || p_registration::text || '/%'
     or not exists (select 1 from storage.objects where bucket_id = 'session-payments' and name = p_path) then
    raise exception 'Bukti bayar tidak valid';
  end if;
  update public.tournament_registration_requests
     set proof_path = p_path, proof_uploaded_at = now(), updated_at = now() where id = r.id;
  perform private.audit_session(r.session_id, 'payment_proof', 'registration', r.id);
end $$;

-- Detail bayar untuk pemilik pendaftaran atau admin sesi.
create or replace function public.get_payment_info(p_registration uuid)
returns table(session_id uuid, session_title text, team_name text, price_idr integer,
              qris_path text, proof_path text, payment_status text)
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select s.id, s.title, r.team_name, s.price_idr, s.qris_path, r.proof_path, r.payment_status
    from public.tournament_registration_requests r
    join public.tournament_sessions s on s.id = r.session_id
   where r.id = p_registration and (r.user_id = auth.uid() or private.session_admin(s.group_id, auth.uid()));
$$;

revoke all on function public.set_session_qris(uuid, text), public.submit_payment_proof(uuid, text), public.get_payment_info(uuid) from public, anon;
grant execute on function public.set_session_qris(uuid, text), public.submit_payment_proof(uuid, text), public.get_payment_info(uuid) to authenticated;

-- Daftar tim yang layak masuk scoring hitungpoint: diterima, dan lunas bila berbayar.
-- Sengaja dapat dibaca tanpa login (dipakai server situs); hanya nama tim dan perwakilan.
create or replace function public.public_series_roster(p_series_id text)
returns table(team_name text, representative_name text)
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select r.team_name, r.representative_name
    from public.tournament_registration_requests r
    join public.tournament_sessions s on s.id = r.session_id
   where s.series_id = p_series_id and s.status <> 'cancelled'
     and r.status in ('accepted', 'checked_in')
     and (s.price_idr = 0 or r.payment_status = 'paid')
   order by r.decided_at nulls last, r.created_at
   limit 200;
$$;
revoke all on function public.public_series_roster(text) from public;
grant execute on function public.public_series_roster(text) to anon, authenticated;
