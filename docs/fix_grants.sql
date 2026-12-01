-- 새 Supabase 프로젝트는 표/함수 접근 권한을 자동으로 주지 않을 수 있어 명시적으로 부여
grant usage on schema public to anon, authenticated;
grant select on profiles, work_rules, office_locations, attendance_records, check_codes, attendance_edits to authenticated;
grant execute on all functions in schema public to authenticated;

-- 프로필이 없는 기존 가입자 보정
insert into profiles (id, name, role, active)
select u.id, coalesce(nullif(u.raw_user_meta_data->>'name',''), split_part(u.email,'@',1)), 'employee', false
from auth.users u where not exists (select 1 from profiles p where p.id = u.id);

-- 가장 먼저 가입한 계정을 관리자로
update profiles set role = 'admin', active = true
where id = (select id from auth.users order by created_at limit 1);
