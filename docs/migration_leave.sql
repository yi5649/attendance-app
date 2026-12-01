-- 2단계: 휴가·반차 (연차 / 오전반차 / 오후반차)

alter table work_rules add column if not exists half_time time not null default '13:00';

create table if not exists leaves (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references profiles(id) on delete cascade,
  leave_date date not null,
  type text not null check (type in ('연차','오전반차','오후반차')),
  reason text,
  created_by uuid references profiles(id),
  created_at timestamptz not null default now(),
  unique (user_id, leave_date)
);

alter table leaves enable row level security;
drop policy if exists "leaves_select" on leaves;
create policy "leaves_select" on leaves for select to authenticated
  using (user_id = auth.uid() or is_admin());
revoke insert, update, delete on leaves from anon, authenticated;
revoke all on leaves from anon;
grant select on leaves to authenticated;

-- 휴가를 반영한 상태 판정: 오전반차는 13:00부터 출근 기준, 오후반차는 13:00 퇴근 기준
create or replace function compute_status_for(p_user uuid, p_date date, p_in timestamptz, p_out timestamptz)
returns text language plpgsql stable security definer set search_path = public as $$
declare r work_rules; lt text; start_t time; end_t time; late boolean; early boolean := false;
begin
  select * into r from work_rules where id = 1;
  select type into lt from leaves where user_id = p_user and leave_date = p_date;
  if p_in is null then return '결석'; end if;
  start_t := r.start_time; end_t := r.end_time;
  if lt = '오전반차' then start_t := r.half_time; end if;
  if lt = '오후반차' then end_t := r.half_time; end if;
  late := (p_in at time zone 'Asia/Seoul')::time > start_t + make_interval(mins => r.late_grace_minutes);
  if p_out is not null then
    early := (p_out at time zone 'Asia/Seoul')::time < end_t;
  end if;
  return case when late and early then '지각·조퇴' when late then '지각' when early then '조퇴' else '출석' end;
end $$;

-- 출결 기록이 저장될 때마다 상태를 자동으로 다시 계산
create or replace function attendance_status_trigger() returns trigger
language plpgsql set search_path = public as $$
begin
  new.status := compute_status_for(new.user_id, new.work_date, new.check_in_at, new.check_out_at);
  return new;
end $$;

drop trigger if exists attendance_status_trg on attendance_records;
create trigger attendance_status_trg before insert or update on attendance_records
  for each row execute function attendance_status_trigger();

-- 휴가 등록: 직원은 본인 것(오늘 이후), 관리자는 누구나·과거도 가능. 연차는 기간(평일만), 반차는 하루.
create or replace function create_leave(
  p_user uuid, p_start date, p_end date, p_type text, p_reason text default null
) returns int
language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid();
  today date := (now() at time zone 'Asia/Seoul')::date;
  n int;
begin
  if uid is null or not exists (select 1 from profiles where id = uid and active) then
    raise exception '사용할 수 없는 계정입니다';
  end if;
  if p_type not in ('연차','오전반차','오후반차') then raise exception '잘못된 휴가 종류입니다'; end if;
  if p_end is null then p_end := p_start; end if;
  if p_start is null then raise exception '날짜를 선택해 주세요'; end if;
  if p_end < p_start then raise exception '종료일이 시작일보다 빠릅니다'; end if;
  if p_type <> '연차' and p_end <> p_start then raise exception '반차는 하루만 선택할 수 있습니다'; end if;
  if p_end - p_start > 60 then raise exception '한 번에 최대 60일까지 등록할 수 있습니다'; end if;
  if p_user <> uid and not is_admin() then raise exception '본인의 휴가만 등록할 수 있습니다'; end if;
  if not is_admin() and p_start < today then raise exception '지난 날짜는 관리자만 입력할 수 있습니다'; end if;
  if not exists (select 1 from profiles where id = p_user) then raise exception '직원을 찾을 수 없습니다'; end if;
  if exists (select 1 from leaves where user_id = p_user and leave_date between p_start and p_end) then
    raise exception '이미 휴가가 등록된 날짜가 포함되어 있습니다';
  end if;

  insert into leaves (user_id, leave_date, type, reason, created_by)
  select p_user, d::date, p_type, nullif(trim(p_reason), ''), uid
    from generate_series(p_start, p_end, interval '1 day') d
   where extract(isodow from d) < 6;
  get diagnostics n = row_count;
  if n = 0 then raise exception '선택한 기간에 평일이 없습니다'; end if;

  update attendance_records set note = note
   where user_id = p_user and work_date between p_start and p_end;
  return n;
end $$;

create or replace function cancel_leave(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid();
  today date := (now() at time zone 'Asia/Seoul')::date;
  l leaves;
begin
  select * into l from leaves where id = p_id;
  if not found then raise exception '휴가를 찾을 수 없습니다'; end if;
  if l.user_id <> uid and not is_admin() then raise exception '본인의 휴가만 취소할 수 있습니다'; end if;
  if not is_admin() and l.leave_date < today then raise exception '지난 휴가는 관리자만 취소할 수 있습니다'; end if;
  delete from leaves where id = p_id;
  update attendance_records set note = note where user_id = l.user_id and work_date = l.leave_date;
end $$;

grant execute on all functions in schema public to authenticated;
