-- 이름 + 비밀번호 로그인: 이름으로 가입 시 등록한 이메일을 찾아 줌
-- 같은 이름이 둘 이상이면 로그인 불가(null) 처리
create or replace function login_email(p_name text) returns text
language sql security definer stable set search_path = public, auth as $$
  select case when count(*) = 1 then min(u.email) end
    from profiles p join auth.users u on u.id = p.id
   where lower(btrim(p.name)) = lower(btrim(p_name))
$$;

-- 가입 전에 같은 이름이 있는지 확인
create or replace function name_taken(p_name text) returns boolean
language sql security definer stable set search_path = public as $$
  select exists (select 1 from profiles where lower(btrim(name)) = lower(btrim(p_name)))
$$;

grant execute on function login_email(text), name_taken(text) to anon, authenticated;

-- 이름 중복 방지 (이미 중복이 있으면 안내만 하고 넘어감)
do $$
begin
  create unique index if not exists profiles_name_unique on profiles (lower(btrim(name)));
exception when unique_violation then
  raise notice '이미 이름이 중복된 계정이 있어 중복 방지 설정은 건너뜁니다.';
end $$;
