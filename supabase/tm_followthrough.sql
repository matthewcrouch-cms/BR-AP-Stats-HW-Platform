-- Test mode: follow-through grading for numeric questions (run once in Supabase → SQL Editor).
-- A numeric question whose answer has an "ft" block is also marked correct when the student's
-- answer matches their OWN earlier line (a + b·x), so one slip isn't penalized twice.
--   prediction: "ft": {"a": "<qid of intercept>", "b": "<qid of slope>", "x": 3.2, "tol": 0.3}
--   residual:   "ft": {"a": "...", "b": "...", "x": 1.9, "y": 71, "tol": 0.6}   (y − (a + b·x))
-- Questions without "ft" (every existing test, including the midterm) score exactly as before.

create or replace function public.tm__correct_ft(q tm_questions, v jsonb, ans jsonb)
 returns boolean
 language plpgsql
 immutable
as $function$
declare f jsonb; x numeric; a numeric; b numeric; e numeric;
begin
  if tm__correct(q, v) then return true; end if;
  f := q.answer -> 'ft';
  if f is null or q.kind in ('mc', 'frq') or v is null or v = 'null'::jsonb or ans is null then return false; end if;
  begin
    x := replace(trim(v #>> '{}'), ',', '')::numeric;
    a := replace(trim(ans ->> (f ->> 'a')), ',', '')::numeric;
    b := replace(trim(ans ->> (f ->> 'b')), ',', '')::numeric;
  exception when others then return false; end;
  if x is null or a is null or b is null then return false; end if;
  e := a + b * (f ->> 'x')::numeric;
  if f ? 'y' then e := (f ->> 'y')::numeric - e; end if;
  return abs(x - e) <= coalesce((f ->> 'tol')::numeric, 0) + 1e-9;
end $function$;

-- same as before, except numeric questions are checked with tm__correct_ft
create or replace function public.tm__score(p_attempt bigint)
 returns numeric
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select coalesce(sum(case when q.kind = 'frq' then coalesce(g.points, 0)
                           when tm__correct_ft(q, a.answers -> q.id, a.answers) then q.points else 0 end), 0)
    from tm_attempts a join tm_questions q on q.test_id = a.test_id and (a.qorder->'q') ? q.id and not q.removed
    left join tm_grades g on g.attempt_id = a.id and g.q_id = q.id
   where a.id = p_attempt;
$function$;
