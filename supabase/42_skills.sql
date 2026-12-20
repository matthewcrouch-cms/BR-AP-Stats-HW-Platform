-- 42_skills.sql — "Skills to practice" on each student's homepage (AP Statistics Supabase project → SQL Editor). Safe to re-run.
-- Contains no student data. Student results come from 43_skills_results_PRIVATE.sql (run after this file).
-- A skill shows as "practice this" when a student is under 70% on it across all evidence, unless their most recent evidence
-- (a later test, a passed corrections reassessment, or the midterm once scores are released) is 70% or better.

create table if not exists aps_skills (
  id       text primary key,
  label    text not null,          -- what students see
  topic    text not null,          -- CED topic, e.g. '2.7'
  sort     int  not null default 0,
  hub_url  text                    -- study hub section
);
create table if not exists aps_skill_tests (     -- tests taken outside the platform (AP Classroom)
  id        text primary key,     -- 'u1a'
  title     text not null,
  taken_on  date not null
);
create table if not exists aps_skill_results (
  student_id  int  not null references aps_students(id) on delete cascade,
  test_id     text not null references aps_skill_tests(id) on delete cascade,
  skill_id    text not null references aps_skills(id) on delete cascade,
  earned      numeric not null,
  possible    numeric not null check (possible > 0),
  primary key (student_id, test_id, skill_id)
);
create table if not exists aps_skill_tm (        -- Test mode questions → skills (multiple choice by number, free response by part)
  test_id  text not null,
  sort     int,
  label    text,
  skills   text[] not null
);
create table if not exists aps_skill_apc (       -- Test corrections reassessment groups → skills
  test_id  text not null,
  grp      text not null,
  skills   text[] not null,
  primary key (test_id, grp)
);
alter table aps_skills enable row level security;
alter table aps_skill_tests enable row level security;
alter table aps_skill_results enable row level security;
alter table aps_skill_tm enable row level security;
alter table aps_skill_apc enable row level security;
revoke all on aps_skills, aps_skill_tests, aps_skill_results, aps_skill_tm, aps_skill_apc from anon, authenticated;

-- ---- The skill list (what students see), with the CED topic and a link to the matching study hub section
insert into aps_skills(id, label, topic, sort, hub_url) values
  ('k1_1', 'Samples and populations: who can the results be generalized to?', '1.1', 1, 'https://matthewcrouch-cms.github.io/APStatsUnit1aStudyHub/#s1'),
  ('k1_2', 'Types of variables (categorical vs. quantitative)', '1.2', 2, 'https://matthewcrouch-cms.github.io/APStatsUnit1aStudyHub/#s1'),
  ('k1_6', 'Describing a distribution (shape, center, variability, outliers)', '1.6', 3, 'https://matthewcrouch-cms.github.io/APStatsUnit1aStudyHub/#s4'),
  ('k1_7', 'Summary statistics: median, IQR, outliers, changing units', '1.7', 4, 'https://matthewcrouch-cms.github.io/APStatsUnit1aStudyHub/#s5'),
  ('k1_9', 'Comparing distributions and z-scores', '1.9', 5, 'https://matthewcrouch-cms.github.io/APStatsUnit1aStudyHub/#s6'),
  ('k1_10q', 'Writing a good investigative question', '1.10', 6, 'https://matthewcrouch-cms.github.io/APStatsUnit1aStudyHub/#s7'),
  ('k1_10s', 'Study vocabulary: observational study vs. experiment, units, treatments, confounding', '1.10', 7, 'https://matthewcrouch-cms.github.io/APStatsUnit1aStudyHub/#s7'),
  ('k1_11', 'Random sampling methods (SRS, stratified, cluster)', '1.11', 8, 'https://matthewcrouch-cms.github.io/APStatsUnit1bStudyHub/#s1'),
  ('k1_12', 'Bias in sampling (nonresponse, response, undercoverage)', '1.12', 9, 'https://matthewcrouch-cms.github.io/APStatsUnit1bStudyHub/#s2'),
  ('k1_13a', 'Parts of a good experiment: control, replication, random assignment', '1.13', 10, 'https://matthewcrouch-cms.github.io/APStatsUnit1bStudyHub/#s3'),
  ('k1_13b', 'Experimental designs: completely randomized, block, matched pairs', '1.13', 11, 'https://matthewcrouch-cms.github.io/APStatsUnit1bStudyHub/#s4'),
  ('k1_13d', 'Conclusions: cause and effect, and who results apply to', '1.13', 12, 'https://matthewcrouch-cms.github.io/APStatsUnit1bStudyHub/#s4'),
  ('k2_1', 'Two-way tables and segmented bar graphs', '2.1–2.2', 13, 'https://matthewcrouch-cms.github.io/APStatsUnit1aStudyHub/#s3'),
  ('k2_4', 'Complement rule ("at least one")', '2.4', 14, 'https://matthewcrouch-cms.github.io/Unit-2a-Review/unit-2a-test.html#t24'),
  ('k2_5', 'Mutually exclusive events', '2.5', 15, 'https://matthewcrouch-cms.github.io/Unit-2a-Review/unit-2a-test.html#t25'),
  ('k2_6', 'Conditional probability', '2.6', 16, 'https://matthewcrouch-cms.github.io/Unit-2a-Review/unit-2a-test.html#t26'),
  ('k2_7i', 'Independent events (multiplying probabilities)', '2.7', 17, 'https://matthewcrouch-cms.github.io/Unit-2a-Review/unit-2a-test.html#t27'),
  ('k2_7u', 'Addition rule: P(A or B), subtracting the overlap', '2.7', 18, 'https://matthewcrouch-cms.github.io/Unit-2a-Review/unit-2a-test.html#t27'),
  ('k2_8', 'Probability distributions for a random variable', '2.8', 19, 'https://matthewcrouch-cms.github.io/Unit-2b-Review/#t28'),
  ('k2_9', 'Expected value (mean) of a random variable', '2.9', 20, 'https://matthewcrouch-cms.github.io/Unit-2b-Review/#t29'),
  ('k2_10c', 'Binomial setting: checking BINS', '2.10', 21, 'https://matthewcrouch-cms.github.io/Unit-2b-Review/#t210'),
  ('k2_10m', 'Binomial mean and standard deviation', '2.10', 22, 'https://matthewcrouch-cms.github.io/Unit-2b-Review/#t210'),
  ('k2_10p', 'Binomial probabilities', '2.10', 23, 'https://matthewcrouch-cms.github.io/Unit-2b-Review/#t210'),
  ('k2_11e', 'Empirical rule (68-95-99.7)', '2.11', 24, 'https://matthewcrouch-cms.github.io/Unit-2b-Review/#t211'),
  ('k2_11p', 'Normal probabilities (area from a value)', '2.11', 25, 'https://matthewcrouch-cms.github.io/Unit-2b-Review/#t211'),
  ('k2_11q', 'Normal percentiles (value from an area)', '2.11', 26, 'https://matthewcrouch-cms.github.io/Unit-2b-Review/#t211')
on conflict (id) do update set label = excluded.label, topic = excluded.topic, sort = excluded.sort, hub_url = excluded.hub_url;

insert into aps_skill_tests(id, title, taken_on) values
  ('u1a', 'Unit 1a Test', '2026-09-17'),
  ('u1b', 'Unit 1b Test', '2026-10-09'),
  ('u1bf', 'Unit 1b Test', '2026-10-09'),
  ('u2a', 'Unit 2a Test', '2026-11-06'),
  ('u2b', 'Unit 2b Test', '2026-12-10')
on conflict (id) do update set title = excluded.title, taken_on = excluded.taken_on;

-- Midterm (Test mode) questions → skills. Unit 5 questions aren't mapped yet.
delete from aps_skill_tm where test_id = 'ap-midterm-u125';
insert into aps_skill_tm(test_id, sort, label, skills) values
  ('ap-midterm-u125', 1, null, array['k1_11']::text[]),
  ('ap-midterm-u125', 2, null, array['k1_12']::text[]),
  ('ap-midterm-u125', 3, null, array['k1_7']::text[]),
  ('ap-midterm-u125', 4, null, array['k1_9']::text[]),
  ('ap-midterm-u125', 5, null, array['k1_7']::text[]),
  ('ap-midterm-u125', 6, null, array['k1_6']::text[]),
  ('ap-midterm-u125', 7, null, array['k1_13b']::text[]),
  ('ap-midterm-u125', 8, null, array['k2_1']::text[]),
  ('ap-midterm-u125', 9, null, array['k2_1']::text[]),
  ('ap-midterm-u125', 10, null, array['k2_7u','k2_7i']::text[]),
  ('ap-midterm-u125', 11, null, array['k2_10p']::text[]),
  ('ap-midterm-u125', 12, null, array['k2_10m']::text[]),
  ('ap-midterm-u125', 13, null, array['k2_11p']::text[]),
  ('ap-midterm-u125', 14, null, array['k2_11q']::text[]),
  ('ap-midterm-u125', null, '1(a)', array['k1_11']::text[]),
  ('ap-midterm-u125', null, '1(b)', array['k1_11']::text[]),
  ('ap-midterm-u125', null, '1(c)', array['k1_12']::text[]),
  ('ap-midterm-u125', null, '1(d)', array['k1_6']::text[]),
  ('ap-midterm-u125', null, '1(e)', array['k1_7']::text[]),
  ('ap-midterm-u125', null, '1(f)', array['k1_7']::text[]),
  ('ap-midterm-u125', null, '2(a)', array['k2_11p']::text[]),
  ('ap-midterm-u125', null, '2(b)', array['k2_11q']::text[]),
  ('ap-midterm-u125', null, '2(c)', array['k1_9']::text[]),
  ('ap-midterm-u125', null, '2(d)', array['k2_10p']::text[]),
  ('ap-midterm-u125', null, '3(a)', array['k2_8']::text[]),
  ('ap-midterm-u125', null, '3(b)', array['k2_9']::text[]),
  ('ap-midterm-u125', null, '3(c)', array['k2_6']::text[]),
  ('ap-midterm-u125', null, '3(d)', array['k2_7i']::text[]);

-- Test corrections reassessment groups → skills
delete from aps_skill_apc where test_id = 'u2b';
insert into aps_skill_apc(test_id, grp, skills) values
  ('u2b', 'G1', array['k2_9']::text[]),
  ('u2b', 'G2', array['k2_8','k2_6']::text[]),
  ('u2b', 'G3', array['k2_11e']::text[]),
  ('u2b', 'G4', array['k2_11p']::text[]),
  ('u2b', 'G5', array['k2_11q']::text[]),
  ('u2b', 'G6', array['k2_10c']::text[]),
  ('u2b', 'G7', array['k2_10m']::text[]),
  ('u2b', 'G8', array['k2_10p']::text[]);

-- ---- Every piece of evidence for one student: AP Classroom tests, corrections reassessments, released Test mode results
create or replace function aps__skill_evidence(p_student int) returns table(skill_id text, earned numeric, possible numeric, src text, at date)
language sql stable security definer set search_path = public as $$
  select r.skill_id, r.earned, r.possible, t.title, t.taken_on
    from aps_skill_results r join aps_skill_tests t on t.id = r.test_id
   where r.student_id = p_student
  union all
  -- Test mode (the midterm): only once the teacher has released scores for the student's class; free response only once graded
  select sk, case when q.kind = 'frq' then g.points when tm__correct(q, a.answers -> q.id) then q.points else 0 end, q.points, x.title, a.submitted_at::date
    from tm_attempts a
    join tm_tests x on x.id = a.test_id
    join tm_windows w on w.test_id = a.test_id and w.section = a.section and w.released
    join tm_questions q on q.test_id = a.test_id and (a.qorder -> 'q') ? q.id and not q.removed
    join aps_skill_tm m on m.test_id = a.test_id and ((q.kind <> 'frq' and m.sort = q.sort) or (q.kind = 'frq' and m.label = q.label))
    left join tm_grades g on g.attempt_id = a.id and g.q_id = q.id
    cross join unnest(m.skills) sk
   where a.student_id = p_student and a.status = 'submitted' and (q.kind <> 'frq' or g.q_id is not null)
  union all
  -- Test corrections: each reassessment question the student answered
  select sk, case when coalesce((p.results -> x.slot ->> 'correct')::boolean, false) then 1 else 0 end, 1, t.title || ' corrections', coalesce(p.completed_at, p.updated_at)::date
    from apc_progress p
    join apc_tests t on t.id = p.test_id
    cross join jsonb_array_elements_text(coalesce(p.slots, '[]')) x(slot)
    join apc_items i on i.test_id = p.test_id and i.id = x.slot and i.kind = 'mc'
    join aps_skill_apc m on m.test_id = p.test_id and m.grp = i.grp
    cross join unnest(m.skills) sk
   where p.student_id = p_student and p.results ? x.slot;
$$;
revoke all on function aps__skill_evidence(int) from public, anon, authenticated;

-- ---- One student's skills: overall %, most recent %, where the evidence came from, and whether to practice it
create or replace function aps__skills_for(p_student int) returns jsonb
language sql stable security definer set search_path = public as $$
  with ev as (select * from aps__skill_evidence(p_student)),
  latest as (select distinct on (skill_id) skill_id, at from ev order by skill_id, at desc),
  agg as (
    select e.skill_id, sum(e.earned) earned, sum(e.possible) possible,
           sum(e.earned) filter (where e.at = l.at) l_earned, sum(e.possible) filter (where e.at = l.at) l_possible,
           (select jsonb_agg(z.src order by z.d) from (select e2.src, min(e2.at) d from ev e2 where e2.skill_id = e.skill_id group by e2.src) z) srcs
      from ev e join latest l on l.skill_id = e.skill_id group by e.skill_id)
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', s.id, 'label', s.label, 'topic', s.topic, 'hub', s.hub_url,
           'pct', round(100 * a.earned / a.possible), 'recent_pct', round(100 * a.l_earned / a.l_possible), 'sources', a.srcs,
           'status', case when a.earned / a.possible >= 0.7 then 'ok' when a.l_earned / a.l_possible >= 0.7 then 'improved' else 'practice' end)
         order by a.earned / a.possible, s.sort), '[]')
    from agg a join aps_skills s on s.id = a.skill_id;
$$;
revoke all on function aps__skills_for(int) from public, anon, authenticated;

-- ---- Student homepage. The hidden Test Student sees a sample so the teacher can preview the card.
create or replace function aps_student_skills(p_token uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare s aps_students := aps_session_student(p_token);
begin
  if s.is_test then
    return jsonb_build_object('sample', true, 'skills', (select jsonb_agg(jsonb_build_object('id', id, 'label', label, 'topic', topic, 'hub', hub_url,
        'pct', p, 'recent_pct', p, 'sources', '["Sample"]'::jsonb, 'status', case when p >= 70 then 'ok' else 'practice' end) order by p)
      from (select k.*, (array[33, 50, 60, 100, 80])[1 + (k.sort % 5)] p from aps_skills k where k.sort <= 8) z));
  end if;
  return jsonb_build_object('sample', false, 'skills', aps__skills_for(s.id));
end $$;
grant execute on function aps_student_skills(uuid) to anon, authenticated;

select 'Skills are ready' as status, (select count(*) from aps_skills) as skills, (select count(*) from aps_skill_tests) as tests,
       (select count(*) from aps_skill_tm) as midterm_questions_mapped, (select count(distinct student_id) from aps_skill_results) as students_with_results;
