-- 55_practice_sets.sql — "Practice these skills": a short personal practice set for each student
-- Safe to re-run. Needs 42_skills.sql. Run in the AP Stats Supabase SQL Editor.
--
-- What it does
--   * Takes the student's weakest "practice" skills (under 70% on their tests, see 42_skills.sql), up to 3,
--     and picks homework problems on the same CED topic (e.g. skill topic 2.10 → problems tagged "2.10 ...").
--   * Only uses homework the student can already see the answers to: assignments that are closed,
--     or that this student has fully finished. Open homework is never used, so practice can't be used to test
--     answers for work that still counts.
--   * Answers are checked here on the server (they never go to the browser). Nothing here changes any grade.
--   * Each practice answer is logged in aps_practice_log (student, part, right/wrong) for the teacher.
-- Supported question types: multiple choice, select-all, matching, numeric, and table. Other parts are skipped.

create table if not exists aps_practice_log (
  id bigserial primary key,
  student_id int not null references aps_students(id) on delete cascade,
  part_id text not null,
  skill_id text,
  correct boolean not null,
  at timestamptz not null default now()
);
create index if not exists aps_practice_log_student on aps_practice_log(student_id, at);
alter table aps_practice_log enable row level security;

-- ---- Which homework assignments a student may practice from (closed, or finished by them; everything for the Test Student)
create or replace function aps__practice_assignments(p_token uuid) returns text[]
language plpgsql stable security definer set search_path = public as $$
declare d jsonb := aps_my_assignments(p_token); s aps_students := aps_session_student(p_token);
begin
  return coalesce((select array_agg(a ->> 'id') from jsonb_array_elements(coalesce(d -> 'assignments', '[]')) a
     where s.is_test or a ->> 'status' = 'closed'
        or (coalesce((a ->> 'parts')::int, 0) > 0 and (a ->> 'done')::int >= (a ->> 'parts')::int)), '{}');
end $$;
revoke all on function aps__practice_assignments(uuid) from public, anon, authenticated;

-- ---- The student's skills to practice (the Test Student gets the sample skills)
create or replace function aps__practice_skills(p_token uuid) returns table(id text, label text, topic text, hub text)
language plpgsql stable security definer set search_path = public as $$
declare s aps_students := aps_session_student(p_token); j jsonb;
begin
  j := (aps_student_skills(p_token)) -> 'skills';
  return query select k ->> 'id', k ->> 'label', k ->> 'topic', k ->> 'hub'
    from jsonb_array_elements(coalesce(j, '[]')) with ordinality x(k, n)
   where k ->> 'status' = 'practice' order by n;
end $$;
revoke all on function aps__practice_skills(uuid) from public, anon, authenticated;

-- ---- Does a homework problem's CED tag ("2.10 The Binomial Distribution") match a skill topic ("2.10", or a range like "2.1–2.2")?
create or replace function aps__topic_match(p_ced text, p_topic text) returns boolean language sql immutable as $$
  select split_part(coalesce(p_ced, ''), ' ', 1) = any(string_to_array(replace(replace(coalesce(p_topic, ''), '–', ','), '-', ','), ','));
$$;

-- ---- Build a set: p_skill = one skill id, or null for the weakest few. Returns problems with no answers.
create or replace function aps_practice_set(p_token uuid, p_skill text default null) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare
  allowed text[] := aps__practice_assignments(p_token);
  sk record; probs jsonb := '[]'; skills jsonb := '[]'; used text[] := '{}'; pr record; nparts int := 0; per int;
begin
  per := case when p_skill is null then 2 else 4 end;   -- problems per skill
  for sk in select * from aps__practice_skills(p_token) k where p_skill is null or k.id = p_skill limit case when p_skill is null then 3 else 1 end loop
    skills := skills || jsonb_build_object('id', sk.id, 'label', sk.label, 'topic', sk.topic, 'hub', sk.hub);
    for pr in
      select b.*, (select jsonb_agg(jsonb_build_object('id', t.id, 'label', t.label, 'kind', t.kind, 'prompt', t.prompt, 'spec', t.spec,
                     'hints', coalesce(t.hints, '[]')) order by t.sort)
                     from aps_parts t where t.problem_id = b.id and t.kind in ('mc', 'multi', 'match', 'numeric', 'table')) parts
        from aps_problems b
       where b.assignment_id = any(allowed) and aps__topic_match(b.ced, sk.topic) and not (b.id = any(used))
         and exists (select 1 from aps_parts t where t.problem_id = b.id and t.kind in ('mc', 'multi', 'match', 'numeric', 'table'))
       order by random() limit per
    loop
      exit when nparts >= 10;
      continue when nparts > 0 and nparts + jsonb_array_length(pr.parts) > 12;   -- keep the set short
      used := used || pr.id;
      nparts := nparts + jsonb_array_length(pr.parts);
      probs := probs || jsonb_build_object('id', pr.id, 'title', pr.title, 'ced', pr.ced, 'stem', pr.stem, 'skill', sk.id, 'parts', pr.parts);
    end loop;
  end loop;
  return jsonb_build_object('skills', skills, 'problems', probs);
end $$;
grant execute on function aps_practice_set(uuid, text) to anon, authenticated;

-- ---- Numbers the way students type them: 0.25, .25, 1,200, 3/4, 25% (a percent is read as 0.25)
create or replace function aps__practice_num(t text) returns numeric language plpgsql immutable as $$
declare x text := replace(replace(trim(coalesce(t, '')), ',', ''), ' ', ''); pct boolean := false;
begin
  if x = '' then return null; end if;
  if right(x, 1) = '%' then pct := true; x := left(x, -1); end if;
  if x ~ '^-?[0-9]*\.?[0-9]+/-?[0-9]*\.?[0-9]+$' then
    return (split_part(x, '/', 1))::numeric / nullif((split_part(x, '/', 2))::numeric, 0);
  end if;
  if x !~ '^-?([0-9]+\.?[0-9]*|\.[0-9]+)(e-?[0-9]+)?$' then return null; end if;
  return case when pct then x::numeric / 100 else x::numeric end;
end $$;

-- ---- Check one answer. Returns {correct, invalid?, msg?, wrong_cells?, answer_display?, explanation?}
create or replace function aps_practice_check(p_token uuid, p_part text, p_answer jsonb, p_reveal boolean default false) returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare
  s aps_students := aps_session_student(p_token);
  p aps_parts; a jsonb; ok boolean := false; msg text; bad jsonb := '[]'; v numeric; k text; skill text; recent int;
begin
  select t.* into p from aps_parts t join aps_problems b on b.id = t.problem_id
   where t.id = p_part and b.assignment_id = any(aps__practice_assignments(p_token));
  if p.id is null then raise exception 'That question isn''t available for practice.'; end if;
  -- the page sends {"a": answer} (so a bare string or list can't be misread on the way in)
  if jsonb_typeof(p_answer) = 'object' and p_answer ? 'a' and (select count(*) from jsonb_object_keys(p_answer)) = 1 then p_answer := p_answer -> 'a'; end if;
  a := p.answer;

  if p_reveal then
    return jsonb_build_object('correct', false, 'revealed', true, 'answer_display', p.answer_display, 'explanation', p.explanation);
  end if;

  if p.kind = 'numeric' then
    v := aps__practice_num(p_answer #>> '{}');
    if v is null then return jsonb_build_object('invalid', true, 'msg', 'Type a number, like 0.25 or 3/4.'); end if;
    ok := abs(v - (a ->> 'v')::numeric) <= coalesce((a ->> 'tol')::numeric, 0.0001)
       or (right(trim(p_answer #>> '{}'), 1) = '%' and abs(v * 100 - (a ->> 'v')::numeric) <= coalesce((a ->> 'tol')::numeric, 0.0001));
    if not ok and a ? 'near' and abs(v - (a #>> '{near,v}')::numeric) <= coalesce((a #>> '{near,tol}')::numeric, 0.0001) then msg := a ->> 'near_msg'; end if;
  elsif p.kind = 'table' then
    for k in select jsonb_object_keys(a -> 'cells') loop
      v := aps__practice_num(p_answer ->> k);
      if v is null or abs(v - (a #>> array['cells', k, 'v'])::numeric) > coalesce((a #>> array['cells', k, 'tol'])::numeric, 0.0001) then bad := bad || to_jsonb(k); end if;
    end loop;
    if jsonb_array_length(bad) = (select count(*) from jsonb_object_keys(a -> 'cells'))
       and not exists (select 1 from jsonb_object_keys(a -> 'cells') c where coalesce(p_answer ->> c, '') <> '') then
      return jsonb_build_object('invalid', true, 'msg', 'Fill in the table first.');
    end if;
    ok := jsonb_array_length(bad) = 0;
    if not ok then msg := 'The boxes outlined in red aren''t right yet.'; end if;
  elsif p.kind = 'mc' then
    if coalesce(p_answer #>> '{}', '') = '' then return jsonb_build_object('invalid', true, 'msg', 'Pick an answer first.'); end if;
    ok := (p_answer #>> '{}') = a ->> 'id';
    if not ok then msg := a -> 'feedback' ->> (p_answer #>> '{}'); end if;
  elsif p.kind = 'multi' then
    if jsonb_typeof(p_answer) <> 'array' or jsonb_array_length(p_answer) = 0 then return jsonb_build_object('invalid', true, 'msg', 'Select at least one answer.'); end if;
    ok := (select coalesce(array_agg(x order by x), '{}') from jsonb_array_elements_text(p_answer) x)
        = (select coalesce(array_agg(x order by x), '{}') from jsonb_array_elements_text(a -> 'ids') x);
  elsif p.kind = 'match' then
    for k in select jsonb_object_keys(a -> 'map') loop
      if coalesce(p_answer ->> k, '') <> a -> 'map' ->> k then bad := bad || to_jsonb(k); end if;
    end loop;
    if jsonb_typeof(p_answer) <> 'object' or (select count(*) from jsonb_object_keys(p_answer)) < (select count(*) from jsonb_object_keys(a -> 'map')) then
      return jsonb_build_object('invalid', true, 'msg', 'Place every card first.');
    end if;
    ok := jsonb_array_length(bad) = 0;
    if not ok then msg := 'The boxes outlined in red aren''t right yet.'; end if;
  else
    raise exception 'That question type isn''t available for practice.';
  end if;

  -- log it (not the Test Student), at most one row per part per minute so repeated clicks don't pile up
  if not s.is_test then
    select count(*) into recent from aps_practice_log where student_id = s.id and part_id = p_part and at > now() - interval '1 minute' and correct = ok;
    if recent = 0 then
      select k2.id into skill from aps__practice_skills(p_token) k2 join aps_problems b on aps__topic_match(b.ced, k2.topic)
       where b.id = p.problem_id limit 1;
      insert into aps_practice_log(student_id, part_id, skill_id, correct) values (s.id, p_part, skill, ok);
    end if;
  end if;

  return jsonb_build_object('correct', ok, 'msg', msg, 'wrong_cells', bad)
      || case when ok then jsonb_build_object('answer_display', p.answer_display, 'explanation', p.explanation) else '{}'::jsonb end;
end $$;
grant execute on function aps_practice_check(uuid, text, jsonb, boolean) to anon, authenticated;

-- ---- Teacher: practice activity per student (for later use on the teacher page)
create or replace function aps_t_practice(p_password text) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(l.student_id, jsonb_build_object('tries', l.n, 'right', l.r, 'last', l.last)), '{}')
    from (select g.student_id, count(*) n, count(*) filter (where g.correct) r, max(g.at) last
            from aps_practice_log g join aps_students st on st.id = g.student_id
            join aps_sections sc on sc.id = st.section and sc.teacher_id = aps_teacher_check(p_password)
           group by g.student_id) l;
$$;
grant execute on function aps_t_practice(text) to anon, authenticated;
