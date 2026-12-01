-- 샘플 데이터 전체 삭제 (샘플 직원·출결·휴가·정정 이력)
delete from auth.users where email like '%@sample.test';
select count(*) as remaining_sample_users from profiles where name like '%(샘플)';
