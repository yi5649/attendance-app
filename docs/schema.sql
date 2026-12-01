-- 출결 관리 앱 데이터베이스 설정 (Supabase SQL Editor에 통째로 붙여 넣고 Run)

-- ========== 표 ==========
create table if not exists profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  name text not null,
  role text not null default 'employee' check (role in ('employee','admin')),
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists work_rules (
  id int primary key default 1 check (id = 1),
  start_time time not null default '09:00',
  end_time time not null default '18:00',
  late_grace_minutes int not null default 0
);
insert into work_rules default values on conflict do nothing;

create table if not exists office_locations (
  id int primary key default 1 check (id = 1),
  name text not null default '사무실',
  lat double precision,
  lng double precision,
  radius_m int not null default 150
);
insert into office_locations default values on conflict do nothing;

create table if not exists attendance_records (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references profiles(id) on delete cascade,
  work_date date not null,
  check_in_at timestamptz,
  check_out_at timestamptz,
  in_method text,
  out_method text,
  in_lat double precision, in_lng double precision, in_outside boolean,
  out_lat double precision, out_lng double precision, out_outside boolean,
  status text not null default '출석',
  note text,
  unique (user_id, work_date)
);

create table if not exists check_codes (
  id uuid primary key default gen_random_uuid(),
  code text not null,
  valid_from timestamptz not null default now(),
  valid_until timestamptz not null,
  created_by uuid references profiles(id)
);

create table if not exists attendance_edits (
  id uuid primary key default gen_random_uuid(),
  record_id uuid references attendance_records(id) on delete cascade,
  edited_by uuid references profiles(id),
  edited_at timestamptz not null default now(),
  field text not null,
  old_value text,
  new_value text,
  reason text not null
);

-- ========== 보조 함수 ==========
create or replace function is_admin() returns boolean
language sql security definer stable set search_path = public as $$
  select exists (select 1 from profiles where id = auth.uid() and role = 'admin' and active)
$$;

create or replace function distance_m(lat1 double precision, lng1 double precision, lat2 double precision, lng2 double precision)
returns double precision language sql immutable as $$
  select 2 * 6371000 * asin(sqrt(
    power(sin(radians(lat2 - lat1) / 2), 2) +
    cos(radians(lat1)) * cos(radians(lat2)) * power(sin(radians(lng2 - lng1) / 2), 2)))
$$;

-- 출근/퇴근 시각으로 상태 자동 판정 (한국 시간 기준)
create or replace function compute_status(p_in timestamptz, p_out timestamptz) returns text
language plpgsql stable set search_path = public as $$
declare r work_rules; late boolean := false; early boolean := false;
begin
  select * into r from work_rules where id = 1;
  if p_in is null then return '결석'; end if;
  late := (p_in at time zone 'Asia/Seoul')::time > r.start_time + make_interval(mins => r.late_grace_minutes);
  if p_out is not null then
    early := (p_out at time zone 'Asia/Seoul')::time < r.end_time;
  end if;
  return case when late and early then '지각·조퇴' when late then '지각' when early then '조퇴' else '출석' end;
end $$;

-- 가입하면 프로필 자동 생성. 맨 처음 가입한 사람은 관리자.
create or replace function handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into profiles (id, name, role)
  values (new.id,
          coalesce(nullif(new.raw_user_meta_data->>'name', ''), split_part(new.email, '@', 1)),
          case when not exists (select 1 from profiles) then 'admin' else 'employee' end);
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function handle_new_user();

-- ========== 직원용: 출근/퇴근 ==========
create or replace function do_check(
  p_type text, p_method text, p_code text default null,
  p_lat double precision default null, p_lng double precision default null
) returns attendance_records
language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid();
  today date := (now() at time zone 'Asia/Seoul')::date;
  o office_locations; outside boolean; rec attendance_records;
begin
  if uid is null or not exists (select 1 from profiles where id = uid and active) then
    raise exception '사용할 수 없는 계정입니다';
  end if;

  if p_method = 'code' then
    if p_code is null or not exists (
      select 1 from check_codes where code = trim(p_code) and now() between valid_from and valid_until
    ) then raise exception '코드가 올바르지 않거나 만료되었습니다'; end if;
  elsif p_method = 'location' then
    if p_lat is null or p_lng is null then raise exception '위치 정보를 받지 못했습니다'; end if;
    select * into o from office_locations where id = 1;
    outside := o.lat is null or distance_m(p_lat, p_lng, o.lat, o.lng) > o.radius_m;
  else
    raise exception '지원하지 않는 방식입니다';
  end if;

  if p_type = 'in' then
    if exists (select 1 from attendance_records where user_id = uid and work_date = today and check_in_at is not null) then
      raise exception '이미 출근 처리되었습니다';
    end if;
    insert into attendance_records (user_id, work_date, check_in_at, in_method, in_lat, in_lng, in_outside)
    values (uid, today, now(), p_method, p_lat, p_lng, outside)
    on conflict (user_id, work_date) do update
      set check_in_at = now(), in_method = p_method, in_lat = p_lat, in_lng = p_lng, in_outside = outside
    returning * into rec;
  elsif p_type = 'out' then
    update attendance_records
       set check_out_at = now(), out_method = p_method, out_lat = p_lat, out_lng = p_lng, out_outside = outside
     where user_id = uid and work_date = today and check_in_at is not null
    returning * into rec;
    if rec.id is null then raise exception '오늘 출근 기록이 없습니다'; end if;
  else
    raise exception '잘못된 요청입니다';
  end if;

  update attendance_records set status = compute_status(check_in_at, check_out_at)
   where id = rec.id returning * into rec;
  return rec;
end $$;

-- ========== 관리자용 ==========
create or replace function admin_create_code(p_minutes int default 30) returns check_codes
language plpgsql security definer set search_path = public as $$
declare rec check_codes;
begin
  if not is_admin() then raise exception '관리자만 사용할 수 있습니다'; end if;
  insert into check_codes (code, valid_until, created_by)
  values (lpad((floor(random() * 1000000))::int::text, 6, '0'),
          now() + make_interval(mins => greatest(p_minutes, 1)), auth.uid())
  returning * into rec;
  return rec;
end $$;

-- 수동 체크와 정정을 하나로: 기록이 없으면 만들고, 있으면 수정. 바뀐 항목은 이력에 남김.
create or replace function admin_upsert_record(
  p_user uuid, p_date date, p_in timestamptz, p_out timestamptz, p_reason text
) returns attendance_records
language plpgsql security definer set search_path = public as $$
declare old attendance_records; rec attendance_records;
begin
  if not is_admin() then raise exception '관리자만 사용할 수 있습니다'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception '사유를 입력해 주세요'; end if;

  select * into old from attendance_records where user_id = p_user and work_date = p_date;

  if not found then
    insert into attendance_records (user_id, work_date, check_in_at, check_out_at, in_method, out_method)
    values (p_user, p_date, p_in, p_out,
            case when p_in is not null then 'manual' end,
            case when p_out is not null then 'manual' end)
    returning * into rec;
    if p_in is not null then
      insert into attendance_edits (record_id, edited_by, field, old_value, new_value, reason)
      values (rec.id, auth.uid(), 'check_in_at', null, p_in::text, p_reason);
    end if;
    if p_out is not null then
      insert into attendance_edits (record_id, edited_by, field, old_value, new_value, reason)
      values (rec.id, auth.uid(), 'check_out_at', null, p_out::text, p_reason);
    end if;
  else
    if p_in is distinct from old.check_in_at then
      insert into attendance_edits (record_id, edited_by, field, old_value, new_value, reason)
      values (old.id, auth.uid(), 'check_in_at', old.check_in_at::text, p_in::text, p_reason);
    end if;
    if p_out is distinct from old.check_out_at then
      insert into attendance_edits (record_id, edited_by, field, old_value, new_value, reason)
      values (old.id, auth.uid(), 'check_out_at', old.check_out_at::text, p_out::text, p_reason);
    end if;
    update attendance_records set
      check_in_at = p_in,
      check_out_at = p_out,
      in_method = case when p_in is distinct from old.check_in_at then 'manual' else in_method end,
      out_method = case when p_out is distinct from old.check_out_at then 'manual' else out_method end
    where id = old.id returning * into rec;
  end if;

  update attendance_records set status = compute_status(check_in_at, check_out_at)
   where id = rec.id returning * into rec;
  return rec;
end $$;

create or replace function admin_set_office(p_lat double precision, p_lng double precision, p_radius int)
returns office_locations language plpgsql security definer set search_path = public as $$
declare rec office_locations;
begin
  if not is_admin() then raise exception '관리자만 사용할 수 있습니다'; end if;
  update office_locations set lat = p_lat, lng = p_lng, radius_m = greatest(p_radius, 20)
   where id = 1 returning * into rec;
  return rec;
end $$;

create or replace function admin_set_user(p_user uuid, p_role text, p_active boolean)
returns profiles language plpgsql security definer set search_path = public as $$
declare rec profiles;
begin
  if not is_admin() then raise exception '관리자만 사용할 수 있습니다'; end if;
  if p_role not in ('employee', 'admin') then raise exception '잘못된 역할입니다'; end if;
  if p_user = auth.uid() and (p_role <> 'admin' or not p_active) then
    raise exception '본인의 관리자 권한은 해제할 수 없습니다';
  end if;
  update profiles set role = p_role, active = p_active where id = p_user returning * into rec;
  return rec;
end $$;

-- ========== 접근 규칙(RLS): 기본은 잠금, 아래만 허용 ==========
alter table profiles enable row level security;
alter table work_rules enable row level security;
alter table office_locations enable row level security;
alter table attendance_records enable row level security;
alter table check_codes enable row level security;
alter table attendance_edits enable row level security;

drop policy if exists "profiles_select" on profiles;
create policy "profiles_select" on profiles for select to authenticated
  using (id = auth.uid() or is_admin());

drop policy if exists "rules_select" on work_rules;
create policy "rules_select" on work_rules for select to authenticated using (true);

drop policy if exists "office_select" on office_locations;
create policy "office_select" on office_locations for select to authenticated using (true);

drop policy if exists "records_select" on attendance_records;
create policy "records_select" on attendance_records for select to authenticated
  using (user_id = auth.uid() or is_admin());

drop policy if exists "codes_select" on check_codes;
create policy "codes_select" on check_codes for select to authenticated using (is_admin());

drop policy if exists "edits_select" on attendance_edits;
create policy "edits_select" on attendance_edits for select to authenticated using (is_admin());

-- 직접 쓰기는 모두 막고, 위의 함수(do_check, admin_*)로만 변경 가능
revoke insert, update, delete on profiles, work_rules, office_locations,
  attendance_records, check_codes, attendance_edits from anon, authenticated;
revoke all on profiles, work_rules, office_locations, attendance_records,
  check_codes, attendance_edits from anon;
