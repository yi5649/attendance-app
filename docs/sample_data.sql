-- 시연용 샘플 데이터: 가짜 직원 6명 + 최근 한 달 출결·휴가·정정 이력
-- 샘플 직원은 로그인할 수 없고, 이메일이 @sample.test 로 끝나서 한 번에 지울 수 있음.
-- 다시 실행하면 기존 샘플을 지우고 새로 만듦.

do $$
declare
  names text[] := array['김민준','이서연','박지호','최수빈','정하늘','강도윤'];
  today date := (now() at time zone 'Asia/Seoul')::date;
  now_kst time := (now() at time zone 'Asia/Seoul')::time;
  uids uuid[] := '{}';
  uid uuid; i int; d date; h int; m int; k int;
  scen text; in_t timestamptz; out_t timestamptz;
  m_in text; m_out text; o_in boolean; o_out boolean;
  adm uuid;
begin
  delete from auth.users where email like '%@sample.test';

  -- 가짜 직원 계정 (비밀번호 없음: 로그인 불가)
  for i in 1..array_length(names, 1) loop
    uid := gen_random_uuid();
    uids := uids || uid;
    insert into auth.users (id, instance_id, aud, role, email, raw_app_meta_data, raw_user_meta_data,
                            created_at, updated_at, confirmation_token, recovery_token, email_change_token_new, email_change)
    values (uid, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
            'sample' || i || '@sample.test', '{"provider":"email","providers":["email"]}'::jsonb,
            jsonb_build_object('name', names[i] || '(샘플)'), now(), now(), '', '', '', '');
  end loop;
  update profiles set active = true, role = 'employee'
   where id in (select id from auth.users where email like '%@sample.test');

  -- 지난 30일 + 오늘, 그리고 앞으로 2주의 휴가를 먼저 만든다 (상태 계산에 필요)
  for i in 1..array_length(uids, 1) loop
    uid := uids[i];
    for d in select g::date from generate_series(today - 30, today + 14, interval '1 day') g loop
      continue when extract(isodow from d) >= 6;
      h := abs(hashtext(uid::text || d::text)) % 100;
      if d < today then
        if h < 4 then
          insert into leaves (user_id, leave_date, type, reason) values (uid, d, '연차', '개인 사유 (샘플)');
        elsif h < 7 then
          insert into leaves (user_id, leave_date, type, reason) values (uid, d, '오전반차', '병원 방문 (샘플)');
        elsif h < 10 then
          insert into leaves (user_id, leave_date, type, reason) values (uid, d, '오후반차', '개인 사유 (샘플)');
        end if;
      elsif d > today and h < 8 then
        insert into leaves (user_id, leave_date, type, reason)
        values (uid, d, case when h < 3 then '연차' when h < 6 then '오전반차' else '오후반차' end, '예정 휴가 (샘플)');
      end if;
    end loop;
  end loop;
  -- 오늘의 휴가: 4번 직원 연차, 5번 직원 오후반차
  insert into leaves (user_id, leave_date, type, reason) values (uids[4], today, '연차', '개인 사유 (샘플)');
  insert into leaves (user_id, leave_date, type, reason) values (uids[5], today, '오후반차', '병원 방문 (샘플)');

  -- 과거 출결 기록
  for i in 1..array_length(uids, 1) loop
    uid := uids[i];
    for d in select g::date from generate_series(today - 30, today - 1, interval '1 day') g loop
      continue when extract(isodow from d) >= 6;
      continue when exists (select 1 from leaves where user_id = uid and leave_date = d and type = '연차');
      h := abs(hashtext(uid::text || d::text)) % 100;
      m := abs(hashtext('m' || uid::text || d::text)) % 60;
      k := abs(hashtext('k' || uid::text || d::text)) % 100;
      m_in := 'location'; m_out := 'location'; o_in := false; o_out := false;

      select type into scen from leaves where user_id = uid and leave_date = d;
      if scen = '오전반차' then
        in_t  := (d + time '12:40' + (m % 25) * interval '1 minute') at time zone 'Asia/Seoul';
        out_t := (d + time '18:00' + (m % 40) * interval '1 minute') at time zone 'Asia/Seoul';
      elsif scen = '오후반차' then
        in_t  := (d + time '08:45' + (m % 15) * interval '1 minute') at time zone 'Asia/Seoul';
        out_t := (d + time '13:00' + (m % 10) * interval '1 minute') at time zone 'Asia/Seoul';
      elsif k < 14 then      -- 지각
        in_t  := (d + time '09:05' + (m % 35) * interval '1 minute') at time zone 'Asia/Seoul';
        out_t := (d + time '18:00' + (m % 30) * interval '1 minute') at time zone 'Asia/Seoul';
      elsif k < 19 then      -- 조퇴
        in_t  := (d + time '08:45' + (m % 15) * interval '1 minute') at time zone 'Asia/Seoul';
        out_t := (d + time '16:30' + (m % 70) * interval '1 minute') at time zone 'Asia/Seoul';
      elsif k < 33 then      -- 연장근무
        in_t  := (d + time '08:40' + (m % 20) * interval '1 minute') at time zone 'Asia/Seoul';
        out_t := (d + time '18:40' + (m * 2) * interval '1 minute') at time zone 'Asia/Seoul';
      elsif k < 40 then      -- 외부(출장·현장) 체크
        in_t  := (d + time '08:30' + (m % 25) * interval '1 minute') at time zone 'Asia/Seoul';
        out_t := (d + time '18:00' + (m % 25) * interval '1 minute') at time zone 'Asia/Seoul';
        o_in := true; o_out := true;
      elsif k < 44 then      -- 코드 체크
        in_t  := (d + time '08:40' + (m % 20) * interval '1 minute') at time zone 'Asia/Seoul';
        out_t := (d + time '18:00' + (m % 20) * interval '1 minute') at time zone 'Asia/Seoul';
        m_in := 'code'; m_out := 'code'; o_in := null; o_out := null;
      else                   -- 정상
        in_t  := (d + time '08:40' + (m % 19) * interval '1 minute') at time zone 'Asia/Seoul';
        out_t := (d + time '18:00' + (m % 29) * interval '1 minute') at time zone 'Asia/Seoul';
      end if;

      insert into attendance_records (user_id, work_date, check_in_at, check_out_at, in_method, out_method, in_outside, out_outside)
      values (uid, d, in_t, out_t, m_in, m_out, o_in, o_out);
    end loop;
  end loop;

  -- 오늘 기록 (09:30 이후에 실행했을 때만): 출근만 찍힌 상태
  if extract(isodow from today) < 6 and now_kst > time '09:30' then
    insert into attendance_records (user_id, work_date, check_in_at, in_method, in_outside) values
      (uids[1], today, (today + time '08:52') at time zone 'Asia/Seoul', 'location', false),
      (uids[2], today, (today + time '09:12') at time zone 'Asia/Seoul', 'location', false),
      (uids[3], today, (today + time '08:41') at time zone 'Asia/Seoul', 'location', true),
      (uids[5], today, (today + time '08:58') at time zone 'Asia/Seoul', 'location', false);
    -- 6번 직원은 오늘 아직 미출근
  end if;

  -- 정정 이력 예시 3건
  select id into adm from profiles where role = 'admin' and active order by created_at limit 1;
  insert into attendance_edits (record_id, edited_by, field, old_value, new_value, reason)
  select r.id, adm, 'check_out_at', (r.check_out_at + interval '3 hours')::text, r.check_out_at::text,
         '퇴근 체크를 깜빡해 늦게 입력, 정시 퇴근 확인 후 정정 (샘플)'
    from attendance_records r
   where r.user_id = uids[1] and r.overtime_minutes = 0 and r.status = '출석'
   order by r.work_date desc limit 3;
end $$;

-- 확인: 직원 6명, 기록 수, 휴가 수
select (select count(*) from profiles where name like '%(샘플)') as sample_users,
       (select count(*) from attendance_records r join profiles p on p.id = r.user_id where p.name like '%(샘플)') as records,
       (select count(*) from leaves l join profiles p on p.id = l.user_id where p.name like '%(샘플)') as leaves;
