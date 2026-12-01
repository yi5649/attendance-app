-- 관리자가 출근/퇴근 시각을 정정하면, 그 시각에 붙어 있던 위치·외부 표시도 함께 지움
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
      out_method = case when p_out is distinct from old.check_out_at then 'manual' else out_method end,
      in_lat = case when p_in is distinct from old.check_in_at then null else in_lat end,
      in_lng = case when p_in is distinct from old.check_in_at then null else in_lng end,
      in_outside = case when p_in is distinct from old.check_in_at then null else in_outside end,
      out_lat = case when p_out is distinct from old.check_out_at then null else out_lat end,
      out_lng = case when p_out is distinct from old.check_out_at then null else out_lng end,
      out_outside = case when p_out is distinct from old.check_out_at then null else out_outside end
    where id = old.id returning * into rec;
  end if;

  update attendance_records set status = compute_status(check_in_at, check_out_at)
   where id = rec.id returning * into rec;
  return rec;
end $$;
