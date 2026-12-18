-- 41_test_mode_updates.sql — AP Stats Test mode updates (run in the AP STATISTICS Supabase project → SQL Editor). Safe to re-run.
-- Run AFTER 36_test_mode_edit.sql. Contains no student data, questions, answer keys or passwords.
--   1) Room + Separate setting groups, each with its own unlock code (Tests → Live)
--   2) "Same score for everyone with this answer" on the Grade FRQs screen (remembered rules; make-ups scored automatically)
--   3) Test mode teacher by teacher + "Give a copy" (Class setup → Test mode for teachers; admin = the teacher who owns the midterm)
-- Until this file is run, the dashboard simply hides these three features; everything else works the same.

do $$ begin
  if to_regclass('public.tm_grades') is null or to_regclass('public.aps_teachers') is null then
    raise exception 'Test mode isn''t set up in this project yet. Run 36_test_mode_edit.sql first (and check you are in the AP Statistics project).';
  end if;
end $$;

-- ============================================================================================
-- 1) ROOM + SEPARATE SETTING GROUPS, each with its own unlock code
-- Each class has two unlock codes per test: the Room code (tm_windows.code) and the Separate setting code (tm_windows.sep_code).
-- Students you move to the Separate setting group stay there for every test (like an accommodation) until you move them back.
-- The Separate setting code unlocks only that group; the Room code unlocks only everyone else. A new code for one group never changes the other.
-- ============================================================================================
create table if not exists tm_separate (
  student_id  int primary key references aps_students(id) on delete cascade,
  added_at    timestamptz not null default now()
);
alter table tm_separate enable row level security;
revoke all on tm_separate from anon, authenticated;

alter table tm_windows add column if not exists sep_code text not null default lpad((floor(random() * 10000))::int::text, 4, '0');

-- Student types the unlock code: the Separate setting code if they're in that group, otherwise the Room code
create or replace function tm_unlock(p_token uuid, p_test text, p_code text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s aps_students; a tm_attempts; w tm_windows; sep boolean;
begin
  s := aps_session_student(p_token);
  a := tm__attempt_for(s, p_test);
  if a.status <> 'paused' then return jsonb_build_object('status', a.status); end if;
  sep := exists (select 1 from tm_separate where student_id = s.id);
  select * into w from tm_windows where test_id = p_test and section = a.section;
  if w.test_id is null or coalesce(p_code, '') <> (case when sep then w.sep_code else w.code end) then
    perform tm__log(a.id, 'bad_code', null);
    return jsonb_build_object('status', 'paused', 'error', 'That code is not right. Ask your teacher.');   -- returned (not raised) so the attempt is logged
  end if;
  update tm_attempts set status = 'active', paused_at = null where id = a.id;
  perform tm__log(a.id, 'unlock', case when sep then 'separate setting code' else 'teacher code' end);
  return jsonb_build_object('status', 'active');
end $$;

-- Teacher: who is in the Separate setting group (your students only), and each class's Separate setting code for this test
create or replace function tm_teacher_sep(p_password text, p_test text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare x tm_tests := tm__own(p_password, p_test); t int := aps_teacher_check(p_password);
begin
  insert into tm_windows(test_id, section) select p_test, se.id from aps_sections se where se.teacher_id = t
    on conflict do nothing;   -- so every class has both codes before the test opens
  return jsonb_build_object(
    'students', coalesce((select jsonb_agg(g.student_id) from tm_separate g join aps_students st on st.id = g.student_id
                            join aps_sections se on se.id = st.section and se.teacher_id = t), '[]'),
    'codes', coalesce((select jsonb_object_agg(w.section, w.sep_code) from tm_windows w join aps_sections se on se.id = w.section and se.teacher_id = t
                         where w.test_id = p_test), '{}'));
end $$;

-- Teacher: move one of your students into (true) or out of (false) the Separate setting group (applies to every test)
create or replace function tm_teacher_sepset(p_password text, p_test text, p_student int, p_on boolean) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare x tm_tests := tm__own(p_password, p_test); t int := aps_teacher_check(p_password);
begin
  if not exists (select 1 from aps_students st join aps_sections se on se.id = st.section where st.id = p_student and se.teacher_id = t) then
    raise exception 'Student not found.'; end if;
  if p_on then insert into tm_separate(student_id) values (p_student) on conflict do nothing;
  else delete from tm_separate where student_id = p_student; end if;
  return jsonb_build_object('ok', true);
end $$;

-- Teacher: a new Separate setting code for one class (the Room code is not changed)
create or replace function tm_teacher_sepnew(p_password text, p_test text, p_section text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare x tm_tests := tm__own(p_password, p_test); t int := aps_teacher_check(p_password); c text; room text; tries int := 0;
begin
  if not exists (select 1 from aps_sections where id = p_section and teacher_id = t) then raise exception 'Class not found.'; end if;
  insert into tm_windows(test_id, section) values (p_test, p_section) on conflict do nothing;
  select code into room from tm_windows where test_id = p_test and section = p_section;
  loop c := lpad((floor(random() * 10000))::int::text, 4, '0'); tries := tries + 1; exit when c <> room or tries > 20; end loop;
  update tm_windows set sep_code = c where test_id = p_test and section = p_section;
  return jsonb_build_object('ok', true, 'code', c);
end $$;

revoke all on function tm_teacher_sep(text, text) from public;
revoke all on function tm_teacher_sepset(text, text, int, boolean) from public;
revoke all on function tm_teacher_sepnew(text, text, text) from public;
grant execute on function tm_unlock(uuid, text, text) to anon, authenticated;
grant execute on function tm_teacher_sep(text, text) to anon, authenticated;
grant execute on function tm_teacher_sepset(text, text, int, boolean) to anon, authenticated;
grant execute on function tm_teacher_sepnew(text, text, text) to anon, authenticated;

-- ============================================================================================
-- 2) "SAME SCORE FOR EVERYONE WITH THIS ANSWER" (grading rules)
-- On a free-response card you can give your score to every student who typed exactly the same answer
-- (every box, explanations included; spacing, capital letters, − vs - and the order of checked boxes don't matter).
-- The rule is remembered in its own table, so re-running a test's question file keeps it, and students who submit
-- that answer later (make-ups) get the same score automatically. Only rule matches are scored automatically:
-- everything else still waits for you to confirm, as before. A grade you gave by hand is never replaced by a rule.
-- ============================================================================================
alter table tm_grades add column if not exists auto boolean not null default false;   -- true = scored by a same-answer rule

create table if not exists tm_rules (
  q_id        text not null references tm_questions(id) on delete cascade,
  fp          text not null,               -- the answer, normalized (built by the dashboard)
  el          jsonb not null default '{}',  -- points for each rubric line
  pts         numeric not null,
  created_at  timestamptz not null default now(),
  primary key (q_id, fp)
);
alter table tm_rules enable row level security;
revoke all on tm_rules from anon, authenticated;

-- A grade you give (or change) on the dashboard is always a hand grade
create or replace function tm_teacher_grade(p_password text, p_attempt bigint, p_q text, p_elements text, p_points numeric, p_comment text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare a tm_attempts; q tm_questions; x tm_tests; el jsonb;
begin
  select * into a from tm_attempts where id = p_attempt;
  if a.id is null then raise exception 'Attempt not found.'; end if;
  x := tm__own(p_password, a.test_id);
  select * into q from tm_questions where id = p_q and test_id = a.test_id and kind = 'frq';
  if q.id is null then raise exception 'Question not found.'; end if;
  if p_points is null then
    delete from tm_grades where attempt_id = a.id and q_id = q.id;
    return jsonb_build_object('ok', true);
  end if;
  if p_points < 0 or p_points > q.points then raise exception 'Points must be between 0 and %.', q.points; end if;
  begin el := coalesce(nullif(p_elements, ''), '{}')::jsonb; exception when others then el := '{}'; end;
  insert into tm_grades(attempt_id, q_id, elements, points, comment, graded_at, auto)
  values (a.id, q.id, el, p_points, nullif(trim(coalesce(p_comment, '')), ''), now(), false)
  on conflict (attempt_id, q_id) do update set elements = excluded.elements, points = excluded.points,
    comment = excluded.comment, graded_at = now(), auto = false;
  return jsonb_build_object('ok', true, 'score', tm__score(a.id), 'pending', tm__pending(a.id));
end $$;

-- Every rule for a test, plus which grades were scored by a rule ({attempt id: [question ids]})
create or replace function tm_teacher_rules(p_password text, p_test text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare x tm_tests := tm__own(p_password, p_test);
begin
  return jsonb_build_object(
    'rules', coalesce((select jsonb_agg(jsonb_build_object('q', r.q_id, 'fp', r.fp, 'el', r.el, 'pts', r.pts) order by r.created_at)
                         from tm_rules r join tm_questions q on q.id = r.q_id where q.test_id = p_test), '[]'),
    'auto', coalesce((select jsonb_object_agg(z.attempt_id::text, z.qs) from (select g.attempt_id, jsonb_agg(g.q_id) qs
                         from tm_grades g join tm_attempts a on a.id = g.attempt_id where a.test_id = p_test and g.auto group by g.attempt_id) z), '{}'));
end $$;

-- Add or change a rule (p_pts null = remove it). p_el is the rubric lines' points as JSON text.
create or replace function tm_teacher_rule(p_password text, p_q text, p_fp text, p_el text, p_pts numeric) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare q tm_questions; x tm_tests;
begin
  select * into q from tm_questions where id = p_q;
  if q.id is null or q.kind <> 'frq' then raise exception 'Question not found.'; end if;
  x := tm__own(p_password, q.test_id);
  if coalesce(p_fp, '') = '' then raise exception 'There is no answer to match.'; end if;
  if p_pts is null then
    delete from tm_rules where q_id = p_q and fp = p_fp;
  else
    if p_pts < 0 or p_pts > q.points then raise exception 'Points must be between 0 and %.', q.points; end if;
    insert into tm_rules(q_id, fp, el, pts) values (p_q, p_fp, coalesce(nullif(p_el, '')::jsonb, '{}'), p_pts)
      on conflict (q_id, fp) do update set el = excluded.el, pts = excluded.pts, created_at = now();
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- Save (or clear) rule-matched scores in one call. p_save = [{a, q, el, pts}], p_clear = [{a, q}].
-- Only touches rule grades (auto = true): a score you gave by hand is never changed here.
create or replace function tm_teacher_autograde(p_password text, p_test text, p_save text, p_clear text) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare x tm_tests := tm__own(p_password, p_test); rows jsonb; d jsonb; r jsonb; q tm_questions; n int := 0;
begin
  begin rows := coalesce(nullif(p_save, ''), '[]')::jsonb; d := coalesce(nullif(p_clear, ''), '[]')::jsonb; exception when others then raise exception 'Bad data.'; end;
  delete from tm_grades g using jsonb_array_elements(d) e
   where g.auto and g.attempt_id = (e->>'a')::bigint and g.q_id = e->>'q'
     and exists (select 1 from tm_attempts a where a.id = g.attempt_id and a.test_id = p_test);
  for r in select * from jsonb_array_elements(rows) loop
    select * into q from tm_questions where id = r->>'q' and test_id = p_test and kind = 'frq';
    continue when q.id is null or not exists (select 1 from tm_attempts a where a.id = (r->>'a')::bigint and a.test_id = p_test and a.status = 'submitted');
    insert into tm_grades(attempt_id, q_id, elements, points, graded_at, auto)
    values ((r->>'a')::bigint, q.id, coalesce(r->'el', '{}'), greatest(0, least(q.points, (r->>'pts')::numeric)), now(), true)
    on conflict (attempt_id, q_id) do update set elements = excluded.elements, points = excluded.points, graded_at = now()
      where tm_grades.auto;
    n := n + 1;
  end loop;
  return jsonb_build_object('ok', true, 'saved', n);
end $$;

revoke all on function tm_teacher_rules(text, text) from public;
revoke all on function tm_teacher_rule(text, text, text, text, numeric) from public;
revoke all on function tm_teacher_autograde(text, text, text, text) from public;
grant execute on function tm_teacher_grade(text, bigint, text, text, numeric, text) to anon, authenticated;
grant execute on function tm_teacher_rules(text, text) to anon, authenticated;
grant execute on function tm_teacher_rule(text, text, text, text, numeric) to anon, authenticated;
grant execute on function tm_teacher_autograde(text, text, text, text) to anon, authenticated;

-- ============================================================================================
-- 3) TEST MODE TEACHER BY TEACHER, and "GIVE A COPY"
-- The admin (the teacher who owns the midterm) gets a "Test mode for teachers" page under Class setup.
-- There they turn Test mode on or off for each teacher, and give a teacher her own copy of one of their tests
-- (questions and answer key only: no students, results or grades). The copy has its own Live view, results and grading,
-- with her own students only. Giving it again refreshes the copy's questions, except questions she edited herself.
-- Anyone who already has a test keeps Test mode on. Test corrections are not affected.
-- ============================================================================================
alter table aps_teachers add column if not exists is_admin boolean not null default false;
alter table aps_teachers add column if not exists tests_enabled boolean not null default false;

-- the admin = the teacher who owns the midterm (or, if there is none, the first teacher in the list)
update aps_teachers set is_admin = true, tests_enabled = true
 where id = coalesce((select teacher_id from tm_tests where id = 'ap-midterm-u125'), (select id from aps_teachers where not hidden order by sort, id limit 1))
   and not exists (select 1 from aps_teachers where is_admin);
update aps_teachers set tests_enabled = true where not tests_enabled and exists (select 1 from tm_tests x where x.teacher_id = aps_teachers.id);

create or replace function tm__admin(p_password text) returns aps_teachers
language plpgsql stable security definer set search_path = public as $$
declare a aps_teachers;
begin
  select * into a from aps_teachers where id = aps_teacher_check(p_password);
  if not coalesce(a.is_admin, false) then raise exception 'Only the admin can do that.'; end if;
  return a;
end $$;
revoke all on function tm__admin(text) from public, anon, authenticated;

-- Who am I: is Test mode on for me, and am I the admin
create or replace function tm_teacher_me(p_password text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare a aps_teachers;
begin
  select * into a from aps_teachers where id = aps_teacher_check(p_password);
  return jsonb_build_object('id', a.id, 'admin', a.is_admin, 'tests_on', a.tests_enabled or a.is_admin);
end $$;

-- Admin: every teacher (not hidden ones), whether Test mode is on, and their tests; plus the admin's own tests to copy
create or replace function tm_admin(p_password text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare a aps_teachers := tm__admin(p_password);
begin
  return jsonb_build_object('me', a.id,
    'teachers', (select coalesce(jsonb_agg(jsonb_build_object('id', te.id, 'name', te.name, 'admin', te.is_admin, 'on', te.tests_enabled or te.is_admin,
        'sections', (select coalesce(jsonb_agg(coalesce(se.label, se.id) order by se.sort, se.id), '[]') from aps_sections se where se.teacher_id = te.id),
        'tests', (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'title', x.title,
                     'taken', (select count(*) from tm_attempts at where at.test_id = x.id)) order by x.created_at), '[]')
                  from tm_tests x where x.teacher_id = te.id)) order by te.sort, te.name), '[]')
      from aps_teachers te where not te.hidden),
    'mine', (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'title', x.title,
                'questions', (select count(*) from tm_questions q where q.test_id = x.id and not q.removed)) order by x.created_at desc), '[]')
      from tm_tests x where x.teacher_id = a.id));
end $$;

-- Admin: turn Test mode on or off for one teacher (her tests, results and grades are kept when it's off)
create or replace function tm_admin_set(p_password text, p_teacher int, p_on boolean) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare a aps_teachers := tm__admin(p_password);
begin
  if p_teacher = a.id and not p_on then raise exception 'You can''t turn Test mode off for yourself.'; end if;
  update aps_teachers set tests_enabled = p_on where id = p_teacher and not hidden;
  if not found then raise exception 'Teacher not found.'; end if;
  return jsonb_build_object('ok', true);
end $$;

-- Admin: give a teacher her own copy of one of the admin's tests (questions + key only).
-- Question ids get "-t<teacher id>"; follow-through links (answer.ft.a / .b) are pointed at the copy's own questions.
create or replace function tm_admin_copy(p_password text, p_test text, p_teacher int) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare a aps_teachers := tm__admin(p_password); src tm_tests; sfx text := '-t' || p_teacher; nid text := p_test || '-t' || p_teacher; existed boolean;
begin
  select * into src from tm_tests where id = p_test and teacher_id = a.id;
  if src.id is null then raise exception 'That test isn''t one of yours.'; end if;
  if p_teacher = a.id then raise exception 'That''s already your test.'; end if;
  if not exists (select 1 from aps_teachers where id = p_teacher and not hidden) then raise exception 'Teacher not found.'; end if;
  existed := exists (select 1 from tm_tests where id = nid);
  insert into tm_tests(id, teacher_id, course, title, minutes, allow_back, calculator, shuffle_questions, shuffle_choices)
    values (nid, p_teacher, src.course, src.title, src.minutes, src.allow_back, src.calculator, src.shuffle_questions, src.shuffle_choices)
    on conflict (id) do nothing;
  insert into tm_questions(id, test_id, version, sort, grp, kind, context, prompt, choices, fixed_choices, answer, points, suffix, spec, part, label, removed)
    select q.id || sfx, nid, q.version, q.sort, q.grp, q.kind, q.context, q.prompt, q.choices, q.fixed_choices,
           case when q.answer ? 'ft' then jsonb_set(jsonb_set(q.answer, '{ft,a}', to_jsonb((q.answer #>> '{ft,a}') || sfx)), '{ft,b}', to_jsonb((q.answer #>> '{ft,b}') || sfx))
                else q.answer end,
           q.points, q.suffix, q.spec, q.part, q.label, q.removed
      from tm_questions q where q.test_id = p_test
    on conflict (id) do update set version = excluded.version, sort = excluded.sort, grp = excluded.grp, kind = excluded.kind, context = excluded.context,
      prompt = excluded.prompt, choices = excluded.choices, fixed_choices = excluded.fixed_choices, answer = excluded.answer, points = excluded.points,
      suffix = excluded.suffix, spec = excluded.spec, part = excluded.part, label = excluded.label, removed = excluded.removed
      where tm_questions.edited_at is null and tm_questions.test_id = nid;
  update aps_teachers set tests_enabled = true where id = p_teacher and not tests_enabled;
  return jsonb_build_object('ok', true, 'id', nid, 'refreshed', existed,
    'questions', (select count(*) from tm_questions where test_id = nid and not removed));
end $$;

revoke all on function tm_teacher_me(text) from public;
revoke all on function tm_admin(text) from public;
revoke all on function tm_admin_set(text, int, boolean) from public;
revoke all on function tm_admin_copy(text, text, int) from public;
grant execute on function tm_teacher_me(text) to anon, authenticated;
grant execute on function tm_admin(text) to anon, authenticated;
grant execute on function tm_admin_set(text, int, boolean) to anon, authenticated;
grant execute on function tm_admin_copy(text, text, int) to anon, authenticated;

-- ============================================================================================
select 'Test mode updates are ready' as status,
       (select name from aps_teachers where is_admin order by id limit 1) as admin,
       (select string_agg(name, ', ' order by sort, name) from aps_teachers where (tests_enabled or is_admin) and not hidden) as test_mode_on_for,
       (select count(*) from tm_separate) as students_in_separate_setting,
       (select count(*) from tm_rules) as same_answer_rules;
