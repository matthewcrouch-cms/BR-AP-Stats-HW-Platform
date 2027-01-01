-- =====================================================================
-- 51: Numbers for the Tests home page tiles: how many are taking each test right now, locked out, submitted,
-- free-response parts left to grade, the class average, and when it was given. (Test students are left out.)
-- The page works without this file (tiles just show fewer numbers). Paste into Supabase → SQL Editor → Run. Safe to re-run.
-- =====================================================================
create or replace function tm_teacher_test_stats(p_password text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare t int;
begin
  t := aps_teacher_check(p_password);
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', x.id,
      'active',    (select count(*) from tm_attempts a join aps_students st on st.id = a.student_id where a.test_id = x.id and a.status = 'active' and not st.is_test),
      'paused',    (select count(*) from tm_attempts a join aps_students st on st.id = a.student_id where a.test_id = x.id and a.status = 'paused' and not st.is_test),
      'submitted', (select count(*) from tm_attempts a join aps_students st on st.id = a.student_id where a.test_id = x.id and a.status = 'submitted' and not st.is_test),
      'pending',   (select coalesce(sum(tm__pending(a.id)), 0) from tm_attempts a join aps_students st on st.id = a.student_id where a.test_id = x.id and a.status = 'submitted' and not st.is_test),
      'avg',       (select round(100 * avg(tm__score(a.id) / nullif(tm__possible_att(a.id), 0)), 1) from tm_attempts a join aps_students st on st.id = a.student_id where a.test_id = x.id and a.status = 'submitted' and not st.is_test),
      'first_at',  (select min(a.started_at) from tm_attempts a join aps_students st on st.id = a.student_id where a.test_id = x.id and not st.is_test),
      'last_at',   (select max(coalesce(a.submitted_at, a.started_at)) from tm_attempts a join aps_students st on st.id = a.student_id where a.test_id = x.id and not st.is_test)))
    from tm_tests x where x.teacher_id = t), '[]');
end $$;
revoke all on function tm_teacher_test_stats(text) from public;
grant execute on function tm_teacher_test_stats(text) to anon, authenticated;
select 'test tile numbers ready' as status;
