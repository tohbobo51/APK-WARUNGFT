-- WarungFT: sesi turnamen, keputusan pendaftaran, slot, cadangan, check-in, room, laporan, dan tombol Bot di grup.
-- Semua perubahan status lewat RPC SECURITY DEFINER; klien tidak bisa menulis tabel langsung.

-- ───────── Helper privat ─────────
create or replace function private.is_global_owner(p_user uuid)
returns boolean language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select exists (select 1 from public.profiles pr where pr.id = p_user and pr.role = 'owner');
$$;

create or replace function private.session_admin(p_group uuid, p_user uuid)
returns boolean language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select p_user is not null and (
    private.is_global_owner(p_user)
    or coalesce((select m.member_role in ('owner', 'admin') from public.group_memberships m
                  where m.group_id = p_group and m.user_id = p_user), false));
$$;

-- ───────── Tabel ─────────
create table if not exists public.tournament_sessions (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null unique references public.chat_groups(id) on delete cascade,
  series_id text not null check (char_length(series_id) between 1 and 100),
  series_name text not null check (char_length(series_name) between 1 and 60),
  title text not null check (char_length(trim(title)) between 1 and 80),
  capacity integer not null check (capacity between 1 and 200),
  price_idr integer not null default 0 check (price_idr >= 0),
  require_payment boolean not null default false,
  waitlist_enabled boolean not null default false,
  rules text not null default '' check (char_length(rules) <= 4000),
  starts_at timestamptz,
  opr_at timestamptz,
  gas_at timestamptz,
  status text not null default 'open' check (status in ('open', 'full', 'running', 'finished', 'cancelled')),
  opr_announced boolean not null default false,
  gas_reminder_sent boolean not null default false,
  gas_announced boolean not null default false,
  checkin_announced boolean not null default false,
  noshow_processed boolean not null default false,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists tournament_sessions_series_idx on public.tournament_sessions (series_id, status);
create index if not exists tournament_sessions_jobs_idx on public.tournament_sessions (status) where status in ('open', 'full', 'running');
alter table public.tournament_sessions enable row level security;
revoke all on public.tournament_sessions from anon, authenticated;
grant select on public.tournament_sessions to authenticated;
drop policy if exists tournament_sessions_member_read on public.tournament_sessions;
create policy tournament_sessions_member_read on public.tournament_sessions for select to authenticated
  using (public.group_role(group_id, (select auth.uid())) is not null);

alter table public.tournament_registration_requests
  add column if not exists session_id uuid references public.tournament_sessions(id) on delete set null,
  add column if not exists payment_status text not null default 'unpaid',
  add column if not exists payment_verified_at timestamptz,
  add column if not exists queue_no integer,
  add column if not exists decided_by uuid references auth.users(id) on delete set null,
  add column if not exists decided_at timestamptz,
  add column if not exists checked_in_at timestamptz;
alter table public.tournament_registration_requests drop constraint if exists tournament_registration_requests_status_check;
alter table public.tournament_registration_requests add constraint tournament_registration_requests_status_check
  check (status in ('requested', 'accepted', 'waitlisted', 'checked_in', 'no_show', 'declined', 'withdrawn'));
alter table public.tournament_registration_requests drop constraint if exists tournament_registration_payment_check;
alter table public.tournament_registration_requests add constraint tournament_registration_payment_check
  check (payment_status in ('unpaid', 'paid'));
create unique index if not exists tournament_reg_session_user_active
  on public.tournament_registration_requests (session_id, user_id)
  where session_id is not null and status in ('requested', 'accepted', 'waitlisted', 'checked_in');
create index if not exists tournament_reg_session_status_idx on public.tournament_registration_requests (session_id, status, queue_no);

create table if not exists public.session_room_credentials (
  session_id uuid primary key references public.tournament_sessions(id) on delete cascade,
  room_id text not null check (char_length(room_id) between 1 and 40),
  room_password text not null check (char_length(room_password) between 1 and 40),
  published_by uuid references auth.users(id) on delete set null,
  published_at timestamptz not null default now()
);
alter table public.session_room_credentials enable row level security;
revoke all on public.session_room_credentials from anon, authenticated;

create table if not exists public.group_message_actions (
  id uuid primary key default gen_random_uuid(),
  message_id uuid not null references public.group_messages(id) on delete cascade,
  group_id uuid not null references public.chat_groups(id) on delete cascade,
  session_id uuid not null references public.tournament_sessions(id) on delete cascade,
  action_key text not null check (action_key in ('set_schedule', 'fill_room', 'open_requests', 'copy_room', 'checkin', 'report_result', 'open_reports')),
  label text not null check (char_length(label) between 1 and 40),
  audience text not null default 'member' check (audience in ('member', 'admin', 'registrant')),
  version integer not null default 1,
  expires_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists group_message_actions_message_idx on public.group_message_actions (message_id);
create index if not exists group_message_actions_session_idx on public.group_message_actions (session_id);
alter table public.group_message_actions enable row level security;
revoke all on public.group_message_actions from anon, authenticated;
grant select on public.group_message_actions to authenticated;
drop policy if exists group_message_actions_read on public.group_message_actions;
create policy group_message_actions_read on public.group_message_actions for select to authenticated
  using (
    public.group_role(group_id, (select auth.uid())) is not null
    and (audience <> 'admin' or public.group_role(group_id, (select auth.uid())) in ('owner', 'admin'))
  );

create table if not exists public.session_reports (
  id uuid primary key default gen_random_uuid(),
  session_id uuid not null references public.tournament_sessions(id) on delete cascade,
  reporter_id uuid not null references auth.users(id) on delete cascade,
  body text not null check (char_length(trim(body)) between 3 and 2000),
  screenshot_path text check (screenshot_path is null or char_length(screenshot_path) <= 500),
  status text not null default 'open' check (status in ('open', 'reviewed', 'closed')),
  handled_by uuid references auth.users(id) on delete set null,
  handled_at timestamptz,
  resolution_note text check (resolution_note is null or char_length(resolution_note) <= 1000),
  created_at timestamptz not null default now()
);
create index if not exists session_reports_session_idx on public.session_reports (session_id, status, created_at desc);
alter table public.session_reports enable row level security;
revoke all on public.session_reports from anon, authenticated;
grant select on public.session_reports to authenticated;
drop policy if exists session_reports_own_read on public.session_reports;
create policy session_reports_own_read on public.session_reports for select to authenticated
  using (reporter_id = (select auth.uid()));

create table if not exists public.session_audit_log (
  id bigint generated always as identity primary key,
  session_id uuid references public.tournament_sessions(id) on delete cascade,
  actor_id uuid,
  action text not null,
  entity text not null,
  entity_id uuid,
  metadata jsonb not null default '{}'::jsonb check (octet_length(metadata::text) <= 4000),
  created_at timestamptz not null default now()
);
alter table public.session_audit_log enable row level security;
revoke all on public.session_audit_log from anon, authenticated;

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'group_message_actions') then
    alter publication supabase_realtime add table public.group_message_actions;
  end if;
end $$;

-- ───────── Helper privat: audit, bot, slot ─────────
create or replace function private.audit_session(p_session uuid, p_action text, p_entity text, p_entity_id uuid, p_meta jsonb default '{}'::jsonb)
returns void language sql security definer set search_path = pg_catalog, public, pg_temp as $$
  insert into public.session_audit_log (session_id, actor_id, action, entity, entity_id, metadata)
  values (p_session, auth.uid(), p_action, p_entity, p_entity_id, coalesce(p_meta, '{}'::jsonb));
$$;

create or replace function private.post_session_bot(p_session uuid, p_body text, p_actions jsonb default '[]'::jsonb)
returns uuid language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare s public.tournament_sessions%rowtype; mid uuid; a jsonb;
begin
  select * into s from public.tournament_sessions where id = p_session;
  if not found then return null; end if;
  insert into public.group_messages (group_id, sender_id, body, message_kind)
  values (s.group_id, null, left(p_body, 9000), 'bot') returning id into mid;
  for a in select * from jsonb_array_elements(coalesce(p_actions, '[]'::jsonb)) loop
    insert into public.group_message_actions (message_id, group_id, session_id, action_key, label, audience, expires_at)
    values (mid, s.group_id, s.id, a->>'key', a->>'label', coalesce(a->>'audience', 'member'), nullif(a->>'expires_at', '')::timestamptz);
  end loop;
  return mid;
end $$;

create or replace function private.accepted_count(p_session uuid)
returns integer language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select count(*)::int from public.tournament_registration_requests r
   where r.session_id = p_session and r.status in ('accepted', 'checked_in');
$$;

create or replace function private.fmt_wib(p_at timestamptz)
returns text language sql stable set search_path = pg_catalog as $$
  select case when p_at is null then '-' else to_char(p_at at time zone 'Asia/Jakarta', 'DD-MM-YYYY HH24.MI') || ' WIB' end;
$$;

-- Sinkronkan status open/full dengan jumlah peserta; umumkan saat slot penuh.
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
      '[]'::jsonb);
  elsif n < s.capacity and s.status = 'full' then
    update public.tournament_sessions set status = 'open', updated_at = now() where id = s.id;
  end if;
end $$;

-- Naikkan pendaftar cadangan sesuai urutan antrean selama slot masih ada.
create or replace function private.promote_waitlist(p_session uuid)
returns integer language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare s public.tournament_sessions%rowtype; r public.tournament_registration_requests%rowtype; promoted integer := 0;
begin
  select * into s from public.tournament_sessions where id = p_session;
  if not found or not s.waitlist_enabled then return 0; end if;
  while private.accepted_count(s.id) < s.capacity loop
    select * into r from public.tournament_registration_requests q
     where q.session_id = s.id and q.status = 'waitlisted' and (not s.require_payment or q.payment_status = 'paid')
     order by q.queue_no nulls last, q.created_at
     limit 1 for update skip locked;
    exit when not found;
    update public.tournament_registration_requests set status = 'accepted', queue_no = null, decided_at = now() where id = r.id;
    insert into public.group_memberships (group_id, user_id, member_role) values (s.group_id, r.user_id, 'member') on conflict do nothing;
    perform private.post_session_bot(s.id, 'Tim ' || r.team_name || ' naik dari daftar cadangan dan resmi terdaftar.', '[]'::jsonb);
    promoted := promoted + 1;
  end loop;
  return promoted;
end $$;

-- ───────── RPC: sesi ─────────
create or replace function public.create_tournament_session(
  p_group uuid, p_series_id text, p_series_name text, p_title text, p_capacity integer,
  p_price_idr integer default 0, p_starts_at timestamptz default null, p_rules text default '',
  p_waitlist boolean default false, p_require_payment boolean default false)
returns uuid language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); sid uuid;
begin
  if me is null then raise exception 'Authentication required'; end if;
  if not private.session_admin(p_group, me) then raise exception 'Hanya owner/admin grup yang dapat membuat sesi'; end if;
  if not exists (select 1 from public.chat_groups g where g.id = p_group and g.deleted_at is null and g.archived_at is null) then
    raise exception 'Grup tidak ditemukan';
  end if;
  insert into public.tournament_sessions (group_id, series_id, series_name, title, capacity, price_idr, starts_at, rules, waitlist_enabled, require_payment, created_by)
  values (p_group, trim(p_series_id), trim(p_series_name), trim(p_title), p_capacity, coalesce(p_price_idr, 0), p_starts_at, coalesce(p_rules, ''), coalesce(p_waitlist, false), coalesce(p_require_payment, false), me)
  returning id into sid;
  perform private.audit_session(sid, 'create', 'session', sid, jsonb_build_object('capacity', p_capacity));
  perform private.post_session_bot(sid,
    'Sesi "' || trim(p_title) || E'" dibuka.\nKapasitas: ' || p_capacity || ' tim.' ||
    case when p_starts_at is not null then E'\nMulai: ' || private.fmt_wib(p_starts_at) else '' end ||
    case when coalesce(p_rules, '') <> '' then E'\n\nAturan:\n' || p_rules else '' end,
    jsonb_build_array(
      jsonb_build_object('key', 'open_requests', 'label', 'Antrean pendaftaran', 'audience', 'admin'),
      jsonb_build_object('key', 'set_schedule', 'label', 'Atur jadwal', 'audience', 'admin'),
      jsonb_build_object('key', 'fill_room', 'label', 'Isi room', 'audience', 'admin'),
      jsonb_build_object('key', 'open_reports', 'label', 'Buka antrean laporan', 'audience', 'admin')));
  return sid;
exception when unique_violation then
  raise exception 'Grup ini sudah memiliki sesi turnamen';
end $$;

create or replace function public.list_open_sessions(p_series_id text default null)
returns table (session_id uuid, series_id text, series_name text, title text, capacity integer, taken integer,
               price_idr integer, starts_at timestamptz, status text, waitlist_enabled boolean, require_payment boolean)
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select s.id, s.series_id, s.series_name, s.title, s.capacity, private.accepted_count(s.id), s.price_idr,
         s.starts_at, s.status, s.waitlist_enabled, s.require_payment
    from public.tournament_sessions s
   where auth.uid() is not null and s.status in ('open', 'full')
     and (p_series_id is null or s.series_id = p_series_id)
   order by s.starts_at nulls last, s.created_at;
$$;

create or replace function public.register_for_session(
  p_session uuid, p_team_name text, p_representative_name text, p_team_id text,
  p_save_profile boolean, p_submit_token uuid)
returns uuid language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare
  me uuid := auth.uid(); s public.tournament_sessions%rowtype; rid uuid;
  t text := trim(coalesce(p_team_name, '')); rep text := trim(coalesce(p_representative_name, ''));
  tid text := nullif(trim(coalesce(p_team_id, '')), '');
begin
  if me is null then raise exception 'Authentication required'; end if;
  if p_submit_token is null or char_length(t) not between 1 and 60 or char_length(rep) not between 1 and 60 or char_length(coalesce(tid, '')) > 30 then
    raise exception 'Data pendaftaran tidak valid';
  end if;
  select * into s from public.tournament_sessions where id = p_session;
  if not found or s.status not in ('open', 'full') then raise exception 'Sesi tidak menerima pendaftaran'; end if;
  if s.status = 'full' and not s.waitlist_enabled then raise exception 'Slot penuh'; end if;
  if coalesce(p_save_profile, false) then
    update public.profiles set default_team_name = t, default_team_representative = rep, default_team_id = tid, updated_at = now() where id = me;
  end if;
  insert into public.tournament_registration_requests (user_id, tournament_id, tournament_name, team_name, representative_name, team_id, submit_token, session_id)
  values (me, s.series_id, s.series_name, t, rep, tid, p_submit_token, s.id)
  on conflict (user_id, submit_token) do nothing returning id into rid;
  if rid is null then
    select r.id into rid from public.tournament_registration_requests r where r.user_id = me and r.submit_token = p_submit_token;
  end if;
  return rid;
exception when unique_violation then
  raise exception 'Anda sudah terdaftar di sesi ini';
end $$;

create or replace function public.withdraw_registration(p_registration uuid)
returns text language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); r public.tournament_registration_requests%rowtype; s public.tournament_sessions%rowtype; was_slot boolean;
begin
  if me is null then raise exception 'Authentication required'; end if;
  select * into r from public.tournament_registration_requests where id = p_registration and user_id = me;
  if not found or r.session_id is null then raise exception 'Pendaftaran tidak ditemukan'; end if;
  select * into s from public.tournament_sessions where id = r.session_id for update;
  select * into r from public.tournament_registration_requests where id = p_registration for update;
  if r.status not in ('requested', 'accepted', 'waitlisted', 'checked_in') then return r.status; end if;
  was_slot := r.status in ('accepted', 'checked_in');
  update public.tournament_registration_requests set status = 'withdrawn', queue_no = null, updated_at = now() where id = r.id;
  if was_slot then
    delete from public.group_memberships where group_id = s.group_id and user_id = me and member_role = 'member';
    perform private.promote_waitlist(s.id);
    perform private.refresh_session_status(s.id);
  end if;
  perform private.audit_session(s.id, 'withdraw', 'registration', r.id);
  return 'withdrawn';
end $$;

create or replace function public.list_session_requests(p_session uuid)
returns table (registration_id uuid, user_id uuid, username text, display_name text, team_name text, representative_name text,
               team_id text, status text, payment_status text, queue_no integer, created_at timestamptz)
language plpgsql stable security definer set search_path = pg_catalog, public, pg_temp as $$
declare s public.tournament_sessions%rowtype;
begin
  select * into s from public.tournament_sessions x where x.id = p_session;
  if not found or not private.session_admin(s.group_id, auth.uid()) then raise exception 'Hanya owner/admin yang dapat melihat antrean'; end if;
  return query
    select r.id, r.user_id, pr.username, pr.display_name, r.team_name, r.representative_name, r.team_id, r.status, r.payment_status, r.queue_no, r.created_at
      from public.tournament_registration_requests r
      left join public.profiles pr on pr.id = r.user_id
     where r.session_id = p_session and r.status in ('requested', 'waitlisted', 'accepted', 'checked_in', 'no_show')
     order by case r.status when 'requested' then 0 when 'waitlisted' then 1 else 2 end, r.queue_no nulls last, r.created_at;
end $$;

create or replace function public.decide_registration(p_registration uuid, p_decision text)
returns text language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); r public.tournament_registration_requests%rowtype; s public.tournament_sessions%rowtype; taken integer; result text;
begin
  if me is null then raise exception 'Authentication required'; end if;
  select * into r from public.tournament_registration_requests where id = p_registration;
  if not found or r.session_id is null then raise exception 'Pendaftaran tidak ditemukan'; end if;
  select * into s from public.tournament_sessions where id = r.session_id for update;
  if not private.session_admin(s.group_id, me) then raise exception 'Hanya owner/admin yang dapat memutuskan'; end if;
  select * into r from public.tournament_registration_requests where id = p_registration for update;
  if p_decision = 'decline' then
    if r.status not in ('requested', 'waitlisted') then raise exception 'Status pendaftaran tidak dapat ditolak'; end if;
    update public.tournament_registration_requests set status = 'declined', queue_no = null, decided_by = me, decided_at = now(), updated_at = now() where id = r.id;
    result := 'declined';
  elsif p_decision = 'accept' then
    if r.status in ('accepted', 'checked_in') then return r.status; end if;
    if r.status not in ('requested', 'waitlisted') then raise exception 'Status pendaftaran tidak dapat diterima'; end if;
    if s.status in ('cancelled', 'finished') then raise exception 'Sesi sudah ditutup'; end if;
    if s.require_payment and r.payment_status <> 'paid' then raise exception 'Pembayaran belum terverifikasi'; end if;
    taken := private.accepted_count(s.id);
    if taken >= s.capacity then
      if not s.waitlist_enabled then raise exception 'Slot penuh'; end if;
      if r.status = 'waitlisted' then return 'waitlisted'; end if;
      update public.tournament_registration_requests
         set status = 'waitlisted', decided_by = me, decided_at = now(), updated_at = now(),
             queue_no = coalesce((select max(q.queue_no) from public.tournament_registration_requests q where q.session_id = s.id), 0) + 1
       where id = r.id;
      result := 'waitlisted';
    else
      update public.tournament_registration_requests set status = 'accepted', queue_no = null, decided_by = me, decided_at = now(), updated_at = now() where id = r.id;
      insert into public.group_memberships (group_id, user_id, member_role) values (s.group_id, r.user_id, 'member') on conflict do nothing;
      perform private.post_session_bot(s.id, 'Tim ' || r.team_name || ' resmi terdaftar (' || (taken + 1) || '/' || s.capacity || ' slot).',
        '[]'::jsonb);
      perform private.refresh_session_status(s.id);
      result := 'accepted';
    end if;
  else
    raise exception 'Keputusan tidak valid';
  end if;
  perform private.audit_session(s.id, 'decide_' || p_decision, 'registration', r.id, jsonb_build_object('result', result));
  return result;
end $$;

-- Verifikasi pembayaran manual oleh admin. Status "paid" tidak pernah ditentukan oleh aplikasi peserta.
create or replace function public.mark_registration_paid(p_registration uuid, p_paid boolean default true)
returns boolean language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare r public.tournament_registration_requests%rowtype; s public.tournament_sessions%rowtype;
begin
  select * into r from public.tournament_registration_requests where id = p_registration;
  if not found or r.session_id is null then raise exception 'Pendaftaran tidak ditemukan'; end if;
  select * into s from public.tournament_sessions where id = r.session_id;
  if auth.uid() is null or not private.session_admin(s.group_id, auth.uid()) then raise exception 'Hanya owner/admin yang dapat memverifikasi pembayaran'; end if;
  update public.tournament_registration_requests
     set payment_status = case when coalesce(p_paid, true) then 'paid' else 'unpaid' end,
         payment_verified_at = case when coalesce(p_paid, true) then now() else null end, updated_at = now()
   where id = r.id;
  perform private.audit_session(s.id, 'payment', 'registration', r.id, jsonb_build_object('paid', coalesce(p_paid, true)));
  return true;
end $$;

create or replace function public.set_session_schedule(p_session uuid, p_opr_at timestamptz, p_gas_at timestamptz, p_starts_at timestamptz default null)
returns boolean language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare s public.tournament_sessions%rowtype; st timestamptz;
begin
  select * into s from public.tournament_sessions where id = p_session for update;
  if not found or auth.uid() is null or not private.session_admin(s.group_id, auth.uid()) then raise exception 'Hanya owner/admin yang dapat mengatur jadwal'; end if;
  if s.status in ('finished', 'cancelled') then raise exception 'Sesi sudah ditutup'; end if;
  if p_opr_at is not null and p_gas_at is not null and p_gas_at < p_opr_at then raise exception 'Waktu GAS harus setelah OPR'; end if;
  st := coalesce(p_starts_at, p_gas_at, s.starts_at);
  update public.tournament_sessions
     set opr_at = p_opr_at, gas_at = p_gas_at, starts_at = st,
         opr_announced = false, gas_reminder_sent = false, gas_announced = false, checkin_announced = false, noshow_processed = false,
         updated_at = now()
   where id = s.id;
  perform private.audit_session(s.id, 'schedule', 'session', s.id);
  perform private.post_session_bot(s.id,
    E'Jadwal diperbarui.\nOPR: ' || private.fmt_wib(p_opr_at) || E'\nGAS: ' || private.fmt_wib(p_gas_at),
    jsonb_build_array(jsonb_build_object('key', 'set_schedule', 'label', 'Atur jadwal', 'audience', 'admin')));
  return true;
end $$;

create or replace function public.publish_room_credentials(p_session uuid, p_room_id text, p_password text)
returns boolean language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare s public.tournament_sessions%rowtype;
begin
  select * into s from public.tournament_sessions where id = p_session;
  if not found or auth.uid() is null or not private.session_admin(s.group_id, auth.uid()) then raise exception 'Hanya owner/admin yang dapat menerbitkan room'; end if;
  if char_length(trim(coalesce(p_room_id, ''))) not between 1 and 40 or char_length(trim(coalesce(p_password, ''))) not between 1 and 40 then
    raise exception 'ID room dan password harus 1–40 karakter';
  end if;
  insert into public.session_room_credentials (session_id, room_id, room_password, published_by, published_at)
  values (s.id, trim(p_room_id), trim(p_password), auth.uid(), now())
  on conflict (session_id) do update set room_id = excluded.room_id, room_password = excluded.room_password, published_by = excluded.published_by, published_at = now();
  perform private.audit_session(s.id, 'room_publish', 'session', s.id);
  perform private.post_session_bot(s.id, 'ID dan password room sudah diterbitkan. Peserta terdaftar dapat menyalinnya lewat tombol di bawah.',
    jsonb_build_array(jsonb_build_object('key', 'copy_room', 'label', 'Lihat & salin room', 'audience', 'registrant')));
  return true;
end $$;

create or replace function public.get_room_credentials(p_session uuid)
returns table (room_id text, room_password text)
language plpgsql stable security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); s public.tournament_sessions%rowtype; ok boolean;
begin
  if me is null then raise exception 'Authentication required'; end if;
  select * into s from public.tournament_sessions x where x.id = p_session;
  if not found then raise exception 'Sesi tidak ditemukan'; end if;
  ok := private.session_admin(s.group_id, me) or exists (
    select 1 from public.tournament_registration_requests r
     where r.session_id = s.id and r.user_id = me and r.status in ('accepted', 'checked_in')
       and (not s.require_payment or r.payment_status = 'paid'));
  if not ok then raise exception 'Anda tidak berhak melihat data room'; end if;
  return query select c.room_id, c.room_password from public.session_room_credentials c where c.session_id = s.id;
end $$;

create or replace function public.session_checkin(p_session uuid)
returns boolean language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); s public.tournament_sessions%rowtype; r public.tournament_registration_requests%rowtype;
begin
  if me is null then raise exception 'Authentication required'; end if;
  select * into s from public.tournament_sessions where id = p_session;
  if not found or s.status not in ('open', 'full', 'running') then raise exception 'Sesi tidak aktif'; end if;
  select * into r from public.tournament_registration_requests
   where session_id = s.id and user_id = me and status in ('accepted', 'checked_in') for update;
  if not found then raise exception 'Anda tidak terdaftar sebagai peserta sesi ini'; end if;
  if r.status = 'checked_in' then return true; end if;
  if s.starts_at is null then raise exception 'Jadwal belum ditetapkan'; end if;
  if now() < s.starts_at - interval '15 minutes' or now() > s.starts_at - interval '5 minutes' then
    raise exception 'Check-in dibuka 15 menit hingga 5 menit sebelum mulai';
  end if;
  update public.tournament_registration_requests set status = 'checked_in', checked_in_at = now(), updated_at = now() where id = r.id;
  perform private.audit_session(s.id, 'checkin', 'registration', r.id);
  return true;
end $$;

create or replace function public.submit_session_report(p_session uuid, p_body text, p_screenshot_path text default null)
returns uuid language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare me uuid := auth.uid(); s public.tournament_sessions%rowtype; rid uuid;
begin
  if me is null then raise exception 'Authentication required'; end if;
  select * into s from public.tournament_sessions where id = p_session;
  if not found then raise exception 'Sesi tidak ditemukan'; end if;
  if not exists (select 1 from public.tournament_registration_requests r where r.session_id = s.id and r.user_id = me and r.status in ('accepted', 'checked_in')) then
    raise exception 'Hanya peserta sesi yang dapat melapor';
  end if;
  if p_screenshot_path is not null and left(p_screenshot_path, char_length(s.group_id::text) + char_length(me::text) + 2) <> s.group_id::text || '/' || me::text || '/' then
    raise exception 'Lokasi bukti tidak valid';
  end if;
  insert into public.session_reports (session_id, reporter_id, body, screenshot_path) values (s.id, me, trim(p_body), p_screenshot_path) returning id into rid;
  perform private.audit_session(s.id, 'report_submit', 'report', rid);
  return rid;
end $$;

create or replace function public.list_session_reports(p_session uuid, p_status text default null)
returns table (report_id uuid, reporter_id uuid, reporter_name text, body text, screenshot_path text, status text, created_at timestamptz, resolution_note text)
language plpgsql stable security definer set search_path = pg_catalog, public, pg_temp as $$
declare s public.tournament_sessions%rowtype;
begin
  select * into s from public.tournament_sessions x where x.id = p_session;
  if not found or auth.uid() is null or not private.session_admin(s.group_id, auth.uid()) then raise exception 'Hanya owner/admin yang dapat melihat laporan'; end if;
  return query
    select q.id, q.reporter_id, coalesce(nullif(pr.display_name, ''), '@' || pr.username), q.body, q.screenshot_path, q.status, q.created_at, q.resolution_note
      from public.session_reports q left join public.profiles pr on pr.id = q.reporter_id
     where q.session_id = s.id and (p_status is null or q.status = p_status)
     order by q.created_at desc limit 100;
end $$;

create or replace function public.resolve_session_report(p_report uuid, p_status text, p_note text default null)
returns boolean language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare q public.session_reports%rowtype; s public.tournament_sessions%rowtype;
begin
  if p_status not in ('reviewed', 'closed') then raise exception 'Status laporan tidak valid'; end if;
  select * into q from public.session_reports where id = p_report;
  if not found then raise exception 'Laporan tidak ditemukan'; end if;
  select * into s from public.tournament_sessions where id = q.session_id;
  if auth.uid() is null or not private.session_admin(s.group_id, auth.uid()) then raise exception 'Hanya owner/admin yang dapat meninjau laporan'; end if;
  update public.session_reports set status = p_status, handled_by = auth.uid(), handled_at = now(), resolution_note = left(p_note, 1000) where id = q.id;
  perform private.audit_session(s.id, 'report_' || p_status, 'report', q.id);
  return true;
end $$;

-- ───────── Pekerjaan terjadwal (OPR/GAS, check-in, no-show) ─────────
create or replace function private.run_session_jobs()
returns void language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare s public.tournament_sessions%rowtype; lost integer;
begin
  for s in select * from public.tournament_sessions
            where status in ('open', 'full', 'running') and (opr_at is not null or gas_at is not null or starts_at is not null)
            for update skip locked loop
    if s.opr_at is not null and not s.opr_announced and now() >= s.opr_at then
      update public.tournament_sessions set opr_announced = true where id = s.id;
      perform private.post_session_bot(s.id, 'OPR sekarang dimulai.', '[]'::jsonb);
    end if;
    if s.gas_at is not null and not s.gas_reminder_sent and now() >= s.gas_at - interval '15 seconds' and now() < s.gas_at + interval '10 minutes' then
      update public.tournament_sessions set gas_reminder_sent = true where id = s.id;
      perform private.post_session_bot(s.id, 'GAS dimulai sekitar 15 detik lagi. Admin, pastikan ID dan password room sudah diisi.',
        case when exists (select 1 from public.session_room_credentials c where c.session_id = s.id) then '[]'::jsonb
             else jsonb_build_array(jsonb_build_object('key', 'fill_room', 'label', 'Isi room', 'audience', 'admin')) end);
    end if;
    if s.gas_at is not null and not s.gas_announced and now() >= s.gas_at then
      update public.tournament_sessions set gas_announced = true, status = 'running', updated_at = now() where id = s.id;
      perform private.post_session_bot(s.id, 'GAS sekarang dimulai. Peserta terdaftar dapat melihat dan menyalin ID room.',
        jsonb_build_array(
          jsonb_build_object('key', 'copy_room', 'label', 'Lihat & salin room', 'audience', 'registrant'),
          jsonb_build_object('key', 'report_result', 'label', 'Laporkan hasil', 'audience', 'registrant')));
    end if;
    if s.starts_at is not null and not s.checkin_announced and now() >= s.starts_at - interval '15 minutes' and now() <= s.starts_at - interval '5 minutes' then
      update public.tournament_sessions set checkin_announced = true where id = s.id;
      perform private.post_session_bot(s.id, 'Check-in dibuka sampai ' || private.fmt_wib(s.starts_at - interval '5 minutes') || '. Tekan Hadir agar slot Anda tidak dilepas.',
        jsonb_build_array(jsonb_build_object('key', 'checkin', 'label', 'Hadir', 'audience', 'registrant',
                                              'expires_at', to_char((s.starts_at - interval '5 minutes') at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'))));
    end if;
    if s.starts_at is not null and s.checkin_announced and not s.noshow_processed and now() > s.starts_at - interval '5 minutes' then
      update public.tournament_sessions set noshow_processed = true where id = s.id;
      update public.tournament_registration_requests set status = 'no_show', updated_at = now() where session_id = s.id and status = 'accepted';
      get diagnostics lost = row_count;
      if lost > 0 then
        perform private.post_session_bot(s.id, lost || ' tim tidak check-in dan slotnya dilepas.', '[]'::jsonb);
        perform private.promote_waitlist(s.id);
        perform private.refresh_session_status(s.id);
      end if;
    end if;
  end loop;
end $$;

do $$
begin
  if exists (select 1 from cron.job where jobname = 'tournament-session-jobs') then
    perform cron.unschedule('tournament-session-jobs');
  end if;
  perform cron.schedule('tournament-session-jobs', '10 seconds', 'select private.run_session_jobs()');
end $$;

-- ───────── Hak eksekusi RPC publik ─────────
do $$
declare f text;
begin
  foreach f in array array[
    'public.create_tournament_session(uuid, text, text, text, integer, integer, timestamptz, text, boolean, boolean)',
    'public.list_open_sessions(text)',
    'public.register_for_session(uuid, text, text, text, boolean, uuid)',
    'public.withdraw_registration(uuid)',
    'public.list_session_requests(uuid)',
    'public.decide_registration(uuid, text)',
    'public.mark_registration_paid(uuid, boolean)',
    'public.set_session_schedule(uuid, timestamptz, timestamptz, timestamptz)',
    'public.publish_room_credentials(uuid, text, text)',
    'public.get_room_credentials(uuid)',
    'public.session_checkin(uuid)',
    'public.submit_session_report(uuid, text, text)',
    'public.list_session_reports(uuid, text)',
    'public.resolve_session_report(uuid, text, text)'
  ] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;
