-- =====================================================================
-- 50: Test mode: multiple choice and free response count EQUALLY (50% / 50%) on any test that has both.
-- The score stays "out of" the test's total points, so percents, Canvas CSVs and students' released scores all just work:
--   score = total points × (½ × MC points earned / MC points possible + ½ × FRQ points earned / FRQ points possible)
-- Example (midterm): 16/20 MC and 21/30 FRQ → 50 × (½ × 0.80 + ½ × 0.70) = 37.5 / 50 = 75%.
-- Tests with only one kind of question score exactly as before.
-- To score one test by raw points instead: update tm_tests set equal_sections = false where id = '<test id>';
-- Paste into Supabase → SQL Editor → Run. Safe to re-run.
-- =====================================================================
do $$ begin
  if to_regprocedure('public.tm__correct_ft(tm_questions, jsonb, jsonb)') is null then
    raise exception 'Run tm_followthrough.sql first (it is in the supabase folder), then run this file again.';
  end if;
end $$;

alter table tm_tests add column if not exists equal_sections boolean not null default true;

create or replace function public.tm__score(p_attempt bigint)
 returns numeric
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  with s as (
    select coalesce(sum(case when q.kind <> 'frq' and tm__correct_ft(q, a.answers -> q.id, a.answers) then q.points else 0 end), 0) as mc,
           coalesce(sum(case when q.kind <> 'frq' then q.points else 0 end), 0) as mc_max,
           coalesce(sum(case when q.kind = 'frq' then coalesce(g.points, 0) else 0 end), 0) as fr,
           coalesce(sum(case when q.kind = 'frq' then q.points else 0 end), 0) as fr_max,
           bool_and(coalesce(t.equal_sections, true)) as eq
      from tm_attempts a join tm_tests t on t.id = a.test_id
      join tm_questions q on q.test_id = a.test_id and (a.qorder->'q') ? q.id and not q.removed
      left join tm_grades g on g.attempt_id = a.id and g.q_id = q.id
     where a.id = p_attempt)
  select case when eq and mc_max > 0 and fr_max > 0
              then round((mc_max + fr_max) * (0.5 * mc / mc_max + 0.5 * fr / fr_max), 2)
              else coalesce(mc + fr, 0) end
    from s;
$function$;

select t.id, t.title, t.equal_sections,
       (select count(*) from tm_questions q where q.test_id = t.id and q.kind = 'frq' and not q.removed) > 0
   and (select count(*) from tm_questions q where q.test_id = t.id and q.kind <> 'frq' and not q.removed) > 0 as has_both_sections
  from tm_tests t order by t.id;
