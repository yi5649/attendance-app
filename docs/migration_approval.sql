-- 가입 승인제: 새로 가입한 사람은 '승인 대기'(active=false)로 시작. 맨 처음 가입자(관리자)만 바로 활성.
create or replace function handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare first_user boolean := not exists (select 1 from profiles);
begin
  insert into profiles (id, name, role, active)
  values (new.id,
          coalesce(nullif(new.raw_user_meta_data->>'name', ''), split_part(new.email, '@', 1)),
          case when first_user then 'admin' else 'employee' end,
          first_user);
  return new;
end $$;
