-- =====================================================================
-- 25 · Test corrections: students can change their list of missed questions (Dec 1)
-- Adds one function; changes nothing else. Run after the test corrections setup. Safe to re-run.
-- A student can start over (back to "Which questions did you miss?") any time before the
-- reassessment starts. After that, the teacher uses "Start this student over" on the dashboard.
-- =====================================================================
create or replace function apc_restart(p_token text, p_test text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me record; r apc_progress;
begin
  select * into me from apc__student(p_token);
  if not apc__is_open(p_test, me.section) then raise exception 'These corrections are not open for your class.'; end if;
  select * into r from apc_progress where test_id = p_test and student_id = me.student_id for update;
  if r.test_id is null then return apc__state(p_test, me.student_id); end if;
  if r.slots is not null then
    raise exception 'You already started the reassessment, so your list is locked. Ask your teacher to start you over.';
  end if;
  delete from apc_progress where test_id = p_test and student_id = me.student_id;
  return apc__state(p_test, me.student_id);
end $$;
grant execute on function apc_restart(text, text) to anon, authenticated;
