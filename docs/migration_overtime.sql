-- 연장근무: 퇴근 기준 시각(18:00) + 유예(30분)를 넘겨 퇴근하면 연장근무로 기록
alter table work_rules add column if not exists overtime_grace_minutes int not null default 30;
alter table attendance_records add column if not exists overtime_minutes int not null default 0;

create or replace function attendance_status_trigger() returns trigger
language plpgsql security definer set search_path = public as $$
declare r work_rules; lt text; end_t time; mins int := 0;
begin
  new.status := compute_status_for(new.user_id, new.work_date, new.check_in_at, new.check_out_at);
  if new.check_out_at is not null then
    select * into r from work_rules where id = 1;
    select type into lt from leaves where user_id = new.user_id and leave_date = new.work_date;
    end_t := case when lt = '오후반차' then r.half_time else r.end_time end;
    mins := floor(extract(epoch from ((new.check_out_at at time zone 'Asia/Seoul') - (new.work_date + end_t))) / 60)::int;
    if mins <= r.overtime_grace_minutes then mins := 0; end if;
  end if;
  new.overtime_minutes := mins;
  return new;
end $$;

-- 기존 기록도 다시 계산
update attendance_records set note = note;
