-- =====================================================================
-- 44_corrections_done.sql  ·  "Corrections finished" card on the teacher Today page
-- Lists students who finished test corrections so the teacher can add the 15 points in the gradebook,
-- then check each one off. Safe to run more than once. Needs corrections_schema.sql first.
-- No student data or answer keys in this file.
-- =====================================================================

-- When the teacher checked this one off as recorded in the gradebook (null = not yet)
alter table apc_progress add column if not exists recorded_at timestamptz;

-- If a finished correction is taken back (override removed), clear the check so it shows up again when they finish
create or replace function apc__clear_recorded() returns trigger language plpgsql as $$
begin
  if not new.passed then new.recorded_at := null; end if;
  return new;
end $$;
drop trigger if exists apc_clear_recorded on apc_progress;
create trigger apc_clear_recorded before update on apc_progress for each row execute function apc__clear_recorded();

-- Finished corrections in this teacher's classes: not checked off yet, plus ones checked off in the last 14 days (for undo)
create or replace function apc_t_done(p_password text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tc record;
begin
  select * into tc from apc__teacher(p_password);
  return jsonb_build_object('rows', (select coalesce(jsonb_agg(jsonb_build_object(
      'test', r.test_id, 'title', t.title, 'student_id', r.student_id, 'name', r.student_name, 'section', r.section,
      'completed_at', r.completed_at, 'override', r.override, 'recorded_at', r.recorded_at)
      order by r.completed_at desc nulls last), '[]')
    from apc_progress r join apc_tests t on t.id = r.test_id
    where r.section = any(tc.sections) and r.passed and not coalesce(r.is_test, false)
      and (r.recorded_at is null or r.recorded_at > now() - interval '14 days')));
end $$;

-- Check off (or undo) one or more: p_items = [{"test":"u2b","student":123}, ...]
create or replace function apc_t_record(p_password text, p_items jsonb, p_on boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tc record; n int;
begin
  select * into tc from apc__teacher(p_password);
  update apc_progress r set recorded_at = case when p_on then now() else null end
    from jsonb_array_elements(coalesce(p_items, '[]')) i
    where r.test_id = i ->> 'test' and r.student_id = (i ->> 'student')::bigint
      and r.section = any(tc.sections) and r.passed;
  get diagnostics n = row_count;
  return jsonb_build_object('ok', true, 'n', n);
end $$;

revoke all on function apc__clear_recorded() from public, anon, authenticated;
grant execute on function apc_t_done(text), apc_t_record(text, jsonb, boolean) to anon, authenticated;

-- Check: should show recorded_at | 1
select 'recorded_at' as added, count(*) as functions from pg_proc where proname = 'apc_t_record';
