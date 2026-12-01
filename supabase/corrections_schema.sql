-- =====================================================================
-- Test Corrections & Reassessment  (apc_ = "AP corrections")
-- Run once in Supabase → SQL Editor. Safe to re-run: it only creates or
-- replaces corrections objects and never touches the homework (aps_) tables.
--
-- Uses the homework platform's own login checks (aps_session_student and
-- aps_teacher_check), so students use their homework PIN and teachers use
-- their dashboard password.
--
-- Answer keys and test content are NOT in this file. They're loaded from a
-- separate content file per test (kept out of the public GitHub repo).
-- =====================================================================

-- ---------- tables ----------
create table if not exists apc_tests (
  id          text primary key,               -- e.g. 'u2a'
  title       text not null,                  -- e.g. 'Unit 2a Test'
  content     jsonb not null,                 -- feedback students see after publish
  created_at  timestamptz not null default now()
);

create table if not exists apc_items (          -- reassessment items (keys stay on the server)
  test_id   text not null references apc_tests(id) on delete cascade,
  id        text not null,                    -- 'G3-1' for multiple choice, 'frq:C:2d' for free response
  kind      text not null check (kind in ('mc','frq')),
  grp       text not null,                    -- skill group, e.g. 'G3'
  ord       int  not null default 0,
  prompt    text not null,                    -- trusted HTML written by the teacher
  choices   jsonb,                            -- mc: [{"id":"a","text":"0.25"}, ...]
  answer    text,                             -- mc: id of the correct choice
  part      text,                             -- frq: '2d'
  version   text,                             -- frq: 'A' | 'B' | 'C'
  key_text  text,                             -- frq: the answer key shown after the student locks in
  criteria  text,                             -- frq: "counts as correct if..."
  primary key (test_id, id)
);

create table if not exists apc_publish (
  test_id       text not null references apc_tests(id) on delete cascade,
  section       text not null,
  published_at  timestamptz not null default now(),
  unpublished   boolean not null default false,
  primary key (test_id, section)
);

create table if not exists apc_progress (
  test_id        text not null references apc_tests(id) on delete cascade,
  student_id     bigint not null,
  student_name   text,
  section        text not null,
  version        text,                        -- FRQ version the student took ('A' or 'B')
  missed_mc      int[]  not null default '{}',
  missed_frq     text[] not null default '{}',
  work           jsonb  not null default '{}', -- {"mc:5":{"reason":..,"choice":"B","reflection":..}, "frq:2d":{...}}
  feedback_done  boolean not null default false,
  slots          jsonb,                        -- reassessment slot ids, fixed on first reassessment
  results        jsonb  not null default '{}', -- {"G3-1":{"correct":true,"tries":2}, "frq:2d":{"correct":false,"answers":[...]}}
  attempt        int    not null default 0,
  attempt_open   boolean not null default false,
  pending        jsonb  not null default '[]', -- slot ids in the current attempt
  done_now       jsonb  not null default '[]', -- slot ids finished in the current attempt
  passed         boolean not null default false,
  override       boolean not null default false,
  completed_at   timestamptz,
  notified_at    timestamptz,
  started_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  primary key (test_id, student_id)
);

alter table apc_progress add column if not exists is_test boolean not null default false;   -- teacher's preview student

create table if not exists apc_settings (k text primary key, v jsonb);

-- Two stages (Dec 2026): multiple choice first, then free response
alter table apc_progress add column if not exists mc_done boolean not null default false;   -- stage 1 finished
alter table apc_progress add column if not exists frq_set boolean not null default false;   -- student has entered their FRQ parts
do $$ begin
  if not exists (select 1 from apc_settings where k = 'two_stage_migrated') then
    -- students who started before the change already entered both lists
    update apc_progress set frq_set = true, mc_done = (slots is not null or cardinality(missed_mc) = 0);
    insert into apc_settings (k, v) values ('two_stage_migrated', to_jsonb(now()));
  end if;
end $$;

-- AP Classroom results uploaded by the teacher: each student's chosen letter per question, in test order
create table if not exists apc_prefill (
  test_id      text not null references apc_tests(id) on delete cascade,
  student_id   bigint not null,
  section      text not null,
  answers      jsonb not null,               -- {"1":"B","2":"D",...}; "-" = left blank
  missed_mc    int[] not null default '{}',
  uploaded_at  timestamptz not null default now(),
  primary key (test_id, student_id)
);
alter table apc_prefill enable row level security;
revoke all on apc_prefill from anon, authenticated;

-- ---------- connection to the homework platform's logins ----------
-- Student: the token from the homework PIN login
create or replace function apc__student(p_token text)
returns table(student_id bigint, student_name text, section text, is_test boolean)
language plpgsql security definer set search_path = public as $$
declare s aps_students;
begin
  begin s := aps_session_student(p_token::uuid);
  exception when invalid_text_representation then raise exception 'SESSION_EXPIRED'; end;
  if s.id is null then raise exception 'SESSION_EXPIRED'; end if;
  return query select s.id::bigint, trim(s.first) || ' ' || trim(s.last), s.section, coalesce(s.is_test, false);
end $$;

-- Teacher: the dashboard password; returns that teacher's sections
create or replace function apc__teacher(p_password text)
returns table(teacher_id bigint, sections text[])
language plpgsql security definer set search_path = public as $$
declare t int;
begin
  t := aps_teacher_check(p_password);
  return query select t::bigint, array(select id from aps_sections where aps_sections.teacher_id = t order by sort, id);
end $$;
revoke all on function apc__student(text), apc__teacher(text) from public, anon, authenticated;

-- Nobody reads these tables directly; everything goes through the functions below.
alter table apc_tests    enable row level security;
alter table apc_items    enable row level security;
alter table apc_publish  enable row level security;
alter table apc_progress enable row level security;
alter table apc_settings enable row level security;
revoke all on apc_tests, apc_items, apc_publish, apc_progress, apc_settings from anon, authenticated;

-- ---------- helpers ----------
-- Items needed to pass: 70%, except 2 of 3 counts as passing
create or replace function apc__need(n int) returns int language sql immutable as $$
  select case when n = 3 then 2 else ceil(n * 0.7)::int end
$$;

-- Open = published for that section, not unpublished, and no later test published there since
create or replace function apc__is_open(p_test text, p_section text) returns boolean language sql stable as $$
  select exists (
    select 1 from apc_publish p
    where p.test_id = p_test and p.section = p_section and not p.unpublished
      and not exists (select 1 from apc_publish q
                      where q.section = p_section and q.test_id <> p_test and not q.unpublished
                        and q.published_at > p.published_at))
$$;

-- FRQ versions a student can use on the reassessment for a missed part: C first, then the version they didn't take
create or replace function apc__frq_versions(p_taken text) returns text[] language sql immutable as $$
  select array['C', case when p_taken = 'A' then 'B' else 'A' end]
$$;

-- Summary of one student's progress (what the student page and dashboard both show)
-- Stages: 'mc' (feedback + reassessment on multiple choice), 'frq' (pick parts, feedback, reassessment), 'done' (result / retries)
create or replace function apc__summary(r apc_progress) returns jsonb language plpgsql stable as $$
declare
  n int := coalesce(jsonb_array_length(r.slots), 0);
  c int := 0; s text; can boolean := false; res jsonb; vers text[];
  groups jsonb := '{}'; g text;
  mc_work boolean; frq_work boolean; frq_added boolean; both_done boolean; stage text; st text;
  nitems int; ndone int;
begin
  mc_work := not exists (select 1 from unnest(r.missed_mc) q where not r.work ? ('mc:' || q));
  frq_work := not exists (select 1 from unnest(r.missed_frq) q where not r.work ? ('frq:' || q));
  frq_added := cardinality(r.missed_frq) = 0 or exists (select 1 from jsonb_array_elements_text(coalesce(r.slots, '[]')) x where x like 'frq:%');
  both_done := r.mc_done and r.frq_set and frq_added and not r.attempt_open;
  stage := case when r.attempt >= 2 then 'done'
                when not (mc_work and r.mc_done) then 'mc'
                when not both_done then 'frq' else 'done' end;
  if r.slots is not null then
    for s in select jsonb_array_elements_text(r.slots) loop
      res := r.results -> s;
      if coalesce((res ->> 'correct')::boolean, false) then c := c + 1;
      else
        if s like 'frq:%' then
          vers := apc__frq_versions(r.version);
          if coalesce(jsonb_array_length(res -> 'answers'), 0) < array_length(vers, 1) then can := true; end if;
        else can := true; end if;
      end if;
      if s like 'frq:%' then
        select i.grp into g from apc_items i where i.test_id = r.test_id and i.kind = 'frq' and i.part = substr(s, 5) limit 1;
      else
        select i.grp into g from apc_items i where i.test_id = r.test_id and i.id = s;
      end if;
      g := coalesce(g, '?');
      groups := jsonb_set(groups, array[g], jsonb_build_array(
        coalesce((groups -> g ->> 0)::int, 0) + case when coalesce((res ->> 'correct')::boolean, false) then 1 else 0 end,
        coalesce((groups -> g ->> 1)::int, 0) + 1));
    end loop;
  end if;
  -- feedback counts for the stage the student is in
  if stage = 'mc' then
    nitems := cardinality(r.missed_mc);
    select count(*) into ndone from unnest(r.missed_mc) q where r.work ? ('mc:' || q);
  else
    nitems := cardinality(r.missed_frq);
    select count(*) into ndone from unnest(r.missed_frq) q where r.work ? ('frq:' || q);
  end if;
  st := case
    when r.passed then 'complete'
    when stage = 'mc' then case when not mc_work then 'feedback' else 'reassess' end
    when stage = 'frq' then case when not r.frq_set then 'frq' when not frq_work then 'feedback' else 'reassess' end
    when r.attempt_open then 'reassess'
    when n = 0 then 'none'                -- listed no misses at all: nothing to correct, no points
    when can then 'retry' else 'stuck' end;
  return jsonb_build_object(
    'stage', stage, 'mc_done', r.mc_done, 'frq_set', r.frq_set,
    'items', nitems, 'feedback_done_count', ndone,
    'feedback_done', case when stage = 'mc' then mc_work else frq_work end,
    'attempt', r.attempt, 'attempt_open', r.attempt_open,
    'correct', c, 'total', n, 'need', case when n > 0 then apc__need(n) else null end,
    'passed', r.passed, 'override', r.override, 'completed_at', r.completed_at,
    'can_retry', (not r.passed and both_done and n > 0 and can),
    'stuck', (not r.passed and both_done and n > 0 and not can),
    'groups', groups, 'status', st);
end $$;

-- Both stages finished: pass if the combined score meets the bar (listing no misses at all earns nothing)
create or replace function apc__evaluate(p_test text, p_student bigint) returns void language plpgsql as $$
declare r apc_progress; sm jsonb;
begin
  select * into r from apc_progress where test_id = p_test and student_id = p_student for update;
  if r.passed then return; end if;
  sm := apc__summary(r);
  if coalesce((sm ->> 'total')::int, 0) > 0 and (sm ->> 'correct')::int >= (sm ->> 'need')::int then
    update apc_progress set passed = true, completed_at = now(), updated_at = now()
     where test_id = p_test and student_id = p_student;
  end if;
end $$;

-- Close the current attempt when every item in it is done. After stage 1 this only marks multiple choice done;
-- once both stages are in, it checks the combined score.
create or replace function apc__maybe_close(p_test text, p_student bigint) returns void language plpgsql as $$
declare r apc_progress;
begin
  select * into r from apc_progress where test_id = p_test and student_id = p_student for update;
  if not r.attempt_open then return; end if;
  if exists (select 1 from jsonb_array_elements_text(r.pending) x
             where not (r.done_now ? x)) then return; end if;
  update apc_progress set attempt_open = false, mc_done = true, updated_at = now()
   where test_id = p_test and student_id = p_student returning * into r;
  if r.frq_set and (cardinality(r.missed_frq) = 0
      or exists (select 1 from jsonb_array_elements_text(r.slots) x where x like 'frq:%')) then
    perform apc__evaluate(p_test, p_student);
  end if;
end $$;

-- What a student may see of a test: the feedback content, never the reassessment keys
create or replace function apc__state(p_test text, p_student bigint) returns jsonb language plpgsql stable as $$
declare t apc_tests; r apc_progress;
begin
  select * into t from apc_tests where id = p_test;
  select * into r from apc_progress where test_id = p_test and student_id = p_student;
  return jsonb_build_object(
    'test', jsonb_build_object('id', t.id, 'title', t.title, 'content', t.content),
    'prefill', (select jsonb_build_object('missed_mc', to_jsonb(f.missed_mc), 'answers', f.answers)
                from apc_prefill f where f.test_id = p_test and f.student_id = p_student),
    'progress', case when r.test_id is null then null else jsonb_build_object(
        'version', r.version, 'missed_mc', to_jsonb(r.missed_mc), 'missed_frq', to_jsonb(r.missed_frq),
        'work', r.work) || apc__summary(r) end);
end $$;

-- ---------- student functions (log in with the homework-platform token) ----------
create or replace function apc_student_home(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me record; out jsonb := '[]'; t record; r apc_progress;
begin
  select * into me from apc__student(p_token);
  for t in select x.id, x.title, p.published_at from apc_tests x join apc_publish p on p.test_id = x.id
           where p.section = me.section and apc__is_open(x.id, me.section) order by p.published_at desc loop
    select * into r from apc_progress where test_id = t.id and student_id = me.student_id;
    out := out || jsonb_build_object('id', t.id, 'title', t.title,
      'status', case when r.test_id is null then 'not_started' else apc__summary(r) ->> 'status' end);
  end loop;
  return jsonb_build_object('name', me.student_name, 'section', me.section, 'tests', out);
end $$;

create or replace function apc_get(p_token text, p_test text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me record;
begin
  select * into me from apc__student(p_token);
  if not apc__is_open(p_test, me.section) then raise exception 'These corrections are not open for your class.'; end if;
  return apc__state(p_test, me.student_id);
end $$;

-- Stage 1: the student's multiple-choice misses (from the teacher's upload when there is one)
create or replace function apc_start(p_token text, p_test text, p_version text, p_mc int[], p_frq text[]) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me record; t apc_tests; nmc int; parts jsonb;
begin
  select * into me from apc__student(p_token);
  if not apc__is_open(p_test, me.section) then raise exception 'These corrections are not open for your class.'; end if;
  select * into t from apc_tests where id = p_test;
  if exists (select 1 from apc_progress where test_id = p_test and student_id = me.student_id) then
    raise exception 'You already started these corrections.'; end if;
  nmc := jsonb_array_length(t.content -> 'mc');
  parts := t.content -> 'frq' -> 'parts';
  p_mc := coalesce(p_mc, '{}'); p_frq := coalesce(p_frq, '{}');
  if exists (select 1 from unnest(p_mc) q where q < 1 or q > nmc) then raise exception 'Unknown question number.'; end if;
  if exists (select 1 from unnest(p_frq) q where not parts ? q) then raise exception 'Unknown free response part.'; end if;
  if cardinality(p_frq) > 0 and coalesce(p_version, '') not in ('A','B') then raise exception 'Pick which free response version you took.'; end if;
  -- If the teacher uploaded AP Classroom results, those decide the multiple-choice misses
  select coalesce(f.missed_mc, p_mc) into p_mc from (select 1) one
    left join apc_prefill f on f.test_id = p_test and f.student_id = me.student_id;
  insert into apc_progress (test_id, student_id, student_name, section, is_test, version, missed_mc, missed_frq, mc_done, frq_set)
  values (p_test, me.student_id, me.student_name, me.section, me.is_test, coalesce(p_version, 'A'),
          coalesce((select array_agg(distinct q order by q) from unnest(p_mc) q), '{}'),
          coalesce((select array_agg(distinct q order by q) from unnest(p_frq) q), '{}'),
          cardinality(p_mc) = 0, cardinality(p_frq) > 0);
  return apc__state(p_test, me.student_id);
end $$;

-- Stage 2: after multiple choice is done, the student enters the free response parts they missed (can be none)
create or replace function apc_set_frq(p_token text, p_test text, p_version text, p_frq text[]) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me record; t apc_tests; r apc_progress; parts jsonb; nver int;
begin
  select * into me from apc__student(p_token);
  if not apc__is_open(p_test, me.section) then raise exception 'These corrections are not open for your class.'; end if;
  select * into t from apc_tests where id = p_test;
  select * into r from apc_progress where test_id = p_test and student_id = me.student_id for update;
  if r.test_id is null then raise exception 'Start your corrections first.'; end if;
  if not r.mc_done then raise exception 'Finish the multiple choice part first.'; end if;
  if r.frq_set then raise exception 'You already entered your free response parts.'; end if;
  parts := t.content -> 'frq' -> 'parts';
  nver := coalesce(jsonb_array_length(t.content -> 'frq' -> 'versions'), 2);
  p_frq := coalesce(p_frq, '{}');
  if exists (select 1 from unnest(p_frq) q where not parts ? q) then raise exception 'Unknown free response part.'; end if;
  if nver = 1 then p_version := t.content -> 'frq' -> 'versions' ->> 0; end if;
  if cardinality(p_frq) > 0 and coalesce(p_version, '') not in ('A','B') then raise exception 'Pick which free response version you took.'; end if;
  update apc_progress set missed_frq = coalesce((select array_agg(distinct q order by q) from unnest(p_frq) q), '{}'),
         version = coalesce(p_version, version), frq_set = true, updated_at = now()
   where test_id = p_test and student_id = me.student_id;
  if cardinality(p_frq) = 0 then perform apc__evaluate(p_test, me.student_id); end if;
  return apc__state(p_test, me.student_id);
end $$;

-- Go back and fix a list: stage 1 (before its reassessment) starts over; stage 2 (before its reassessment) resets only free response
create or replace function apc_restart(p_token text, p_test text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me record; r apc_progress;
begin
  select * into me from apc__student(p_token);
  if not apc__is_open(p_test, me.section) then raise exception 'These corrections are not open for your class.'; end if;
  select * into r from apc_progress where test_id = p_test and student_id = me.student_id for update;
  if r.test_id is null then return apc__state(p_test, me.student_id); end if;
  if r.slots is null and not r.passed then
    delete from apc_progress where test_id = p_test and student_id = me.student_id;
  elsif r.mc_done and r.frq_set and not r.passed and not r.attempt_open
        and not exists (select 1 from jsonb_array_elements_text(coalesce(r.slots, '[]')) x where x like 'frq:%') then
    update apc_progress set missed_frq = '{}', frq_set = false,
           work = (select coalesce(jsonb_object_agg(k, v), '{}') from jsonb_each(work) w(k, v) where k not like 'frq:%'),
           updated_at = now()
     where test_id = p_test and student_id = me.student_id;
  else
    raise exception 'You already started the reassessment, so your list is locked. Ask your teacher to start you over.';
  end if;
  return apc__state(p_test, me.student_id);
end $$;

create or replace function apc_save_work(p_token text, p_test text, p_item text, p_reason text, p_choice text, p_reflection text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me record; r apc_progress; total int; n int;
begin
  select * into me from apc__student(p_token);
  if not apc__is_open(p_test, me.section) then raise exception 'These corrections are not open for your class.'; end if;
  select * into r from apc_progress where test_id = p_test and student_id = me.student_id for update;
  if r.test_id is null then raise exception 'Start your corrections first.'; end if;
  if not ((p_item like 'mc:%' and substr(p_item, 4)::int = any(r.missed_mc)) or
          (p_item like 'frq:%' and substr(p_item, 5) = any(r.missed_frq))) then raise exception 'That question is not on your list.'; end if;
  if coalesce(p_reason, '') = '' then raise exception 'Pick why you missed it.'; end if;
  if p_item like 'mc:%' and coalesce(p_choice, '') = '' then raise exception 'Pick which answer you chose.'; end if;
  if length(trim(coalesce(p_reflection, ''))) < 10 then raise exception 'Write a full sentence about what you will do next time.'; end if;
  update apc_progress set work = work || jsonb_build_object(p_item, jsonb_build_object(
      'reason', p_reason, 'choice', p_choice, 'reflection', left(trim(p_reflection), 600), 'at', now())),
      updated_at = now()
   where test_id = p_test and student_id = me.student_id returning * into r;
  total := coalesce(array_length(r.missed_mc, 1), 0) + coalesce(array_length(r.missed_frq, 1), 0);
  select count(*) into n from jsonb_object_keys(r.work);
  if n >= total and not r.feedback_done then
    update apc_progress set feedback_done = true where test_id = p_test and student_id = me.student_id;
  end if;
  return apc__state(p_test, me.student_id);
end $$;

-- Start (or continue) a reassessment; returns the items to answer now, without keys.
-- Stage 1: multiple-choice items for the skills missed. Stage 2: the missed FRQ parts. Then retries cover anything still wrong.
create or replace function apc_reassess(p_token text, p_test text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me record; r apc_progress; sl jsonb := '[]'; pend jsonb := '[]'; s text; res jsonb; vers text[];
        items jsonb := '[]'; it apc_items; v text; nused int; mc_work boolean; frq_work boolean; frq_added boolean;
begin
  select * into me from apc__student(p_token);
  if not apc__is_open(p_test, me.section) then raise exception 'These corrections are not open for your class.'; end if;
  select * into r from apc_progress where test_id = p_test and student_id = me.student_id for update;
  if r.test_id is null then raise exception 'Start your corrections first.'; end if;
  if r.passed then return apc__state(p_test, me.student_id) || jsonb_build_object('items', '[]'::jsonb); end if;
  vers := apc__frq_versions(r.version);
  mc_work := not exists (select 1 from unnest(r.missed_mc) q where not r.work ? ('mc:' || q));
  frq_work := not exists (select 1 from unnest(r.missed_frq) q where not r.work ? ('frq:' || q));
  frq_added := cardinality(r.missed_frq) = 0 or exists (select 1 from jsonb_array_elements_text(coalesce(r.slots, '[]')) x where x like 'frq:%');

  if not r.mc_done then
    -- stage 1: every multiple-choice item in each skill group the student missed
    if not mc_work then raise exception 'Finish the feedback for every question first.'; end if;
    if r.slots is null then
      select coalesce(jsonb_agg(i.id order by i.grp, i.ord), '[]') into sl
        from apc_items i
       where i.test_id = p_test and i.kind = 'mc'
         and i.grp in (select distinct (e ->> 'group') from apc_tests t, jsonb_array_elements(t.content -> 'mc') e
                       where t.id = p_test and (e ->> 'q')::int = any(r.missed_mc));
      update apc_progress set slots = sl, attempt = 1, attempt_open = true, pending = sl, done_now = '[]', updated_at = now()
       where test_id = p_test and student_id = me.student_id returning * into r;
    end if;
  elsif not r.frq_set then
    raise exception 'Enter the free response parts you missed first.';
  elsif not frq_added then
    -- stage 2: one slot per missed free response part
    if not frq_work then raise exception 'Finish the feedback for every question first.'; end if;
    select coalesce(jsonb_agg('frq:' || q order by q), '[]') into sl from unnest(r.missed_frq) q;
    update apc_progress set slots = coalesce(slots, '[]') || sl, attempt = greatest(attempt, 1), attempt_open = true,
           pending = sl, done_now = '[]', updated_at = now()
     where test_id = p_test and student_id = me.student_id returning * into r;
  elsif not r.attempt_open then
    -- retry: anything still wrong (FRQ only while an unused version is left)
    for s in select jsonb_array_elements_text(r.slots) loop
      res := r.results -> s;
      if coalesce((res ->> 'correct')::boolean, false) then continue; end if;
      if s like 'frq:%' and coalesce(jsonb_array_length(res -> 'answers'), 0) >= array_length(vers, 1) then continue; end if;
      pend := pend || to_jsonb(s);
    end loop;
    if jsonb_array_length(pend) = 0 then
      return apc__state(p_test, me.student_id) || jsonb_build_object('items', '[]'::jsonb);
    end if;
    update apc_progress set attempt = attempt + 1, attempt_open = true, pending = pend, done_now = '[]', updated_at = now()
     where test_id = p_test and student_id = me.student_id returning * into r;
  end if;

  for s in select jsonb_array_elements_text(r.pending) loop
    if r.done_now ? s then continue; end if;
    if s like 'frq:%' then
      nused := coalesce(jsonb_array_length(r.results -> s -> 'answers'), 0);
      -- an answer already locked in this attempt (waiting for a self-score) keeps its version
      if nused > 0 and (r.results -> s -> 'answers' -> (nused - 1) ->> 'ok') is null then v := vers[nused];
      else v := vers[nused + 1]; end if;
      select * into it from apc_items where test_id = p_test and kind = 'frq' and part = substr(s, 5) and version = v;
      items := items || jsonb_build_object('slot', s, 'kind', 'frq', 'grp', it.grp, 'part', it.part, 'version', v, 'prompt', it.prompt,
        'locked', case when nused > 0 and (r.results -> s -> 'answers' -> (nused - 1) ->> 'ok') is null
                       then jsonb_build_object('answer', r.results -> s -> 'answers' -> (nused - 1) ->> 'text', 'key', it.key_text, 'criteria', it.criteria)
                       else null end);
    else
      select * into it from apc_items where test_id = p_test and id = s;
      items := items || jsonb_build_object('slot', s, 'kind', 'mc', 'grp', it.grp, 'prompt', it.prompt,
        'choices', (select jsonb_agg(jsonb_build_object('id', c ->> 'id', 'text', c ->> 'text')) from jsonb_array_elements(it.choices) c));
    end if;
  end loop;
  return apc__state(p_test, me.student_id) || jsonb_build_object('items', items);
end $$;

-- Grade the multiple-choice answers for the current attempt. Says right/wrong, never which choice is right.
create or replace function apc_submit_mc(p_token text, p_test text, p_answers jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me record; r apc_progress; s text; it apc_items; ok boolean; res jsonb; marks jsonb := '{}';
begin
  select * into me from apc__student(p_token);
  if not apc__is_open(p_test, me.section) then raise exception 'These corrections are not open for your class.'; end if;
  select * into r from apc_progress where test_id = p_test and student_id = me.student_id for update;
  if r.test_id is null or not r.attempt_open then raise exception 'Start the reassessment first.'; end if;
  for s in select jsonb_array_elements_text(r.pending) loop
    if s like 'frq:%' or r.done_now ? s then continue; end if;
    if not (p_answers ? s) then raise exception 'Answer every multiple choice question.'; end if;
  end loop;
  for s in select jsonb_array_elements_text(r.pending) loop
    if s like 'frq:%' or r.done_now ? s then continue; end if;
    select * into it from apc_items where test_id = p_test and id = s;
    ok := (p_answers ->> s) = it.answer;
    res := coalesce(r.results -> s, '{}');
    r.results := r.results || jsonb_build_object(s, jsonb_build_object(
      'correct', coalesce((res ->> 'correct')::boolean, false) or ok,
      'tries', coalesce((res ->> 'tries')::int, 0) + 1));
    r.done_now := r.done_now || to_jsonb(s);
    marks := marks || jsonb_build_object(s, ok);
  end loop;
  update apc_progress set results = r.results, done_now = r.done_now, updated_at = now()
   where test_id = p_test and student_id = me.student_id;
  perform apc__maybe_close(p_test, me.student_id);
  return apc__state(p_test, me.student_id) || jsonb_build_object('marks', marks);
end $$;

-- Free response, step 1: lock in an answer, get the key back
create or replace function apc_frq_lock(p_token text, p_test text, p_slot text, p_answer text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me record; r apc_progress; vers text[]; ans jsonb; n int; it apc_items;
begin
  select * into me from apc__student(p_token);
  if not apc__is_open(p_test, me.section) then raise exception 'These corrections are not open for your class.'; end if;
  select * into r from apc_progress where test_id = p_test and student_id = me.student_id for update;
  if r.test_id is null or not r.attempt_open or not (r.pending ? p_slot) or r.done_now ? p_slot or p_slot not like 'frq:%' then
    raise exception 'That question is not part of this attempt.'; end if;
  if length(trim(coalesce(p_answer, ''))) < 1 then raise exception 'Type your answer first.'; end if;
  vers := apc__frq_versions(r.version);
  ans := coalesce(r.results -> p_slot -> 'answers', '[]');
  n := jsonb_array_length(ans);
  if n > 0 and (ans -> (n - 1) ->> 'ok') is null then raise exception 'You already locked in an answer. Score it first.'; end if;
  if n >= array_length(vers, 1) then raise exception 'No more versions of this question.'; end if;
  select * into it from apc_items where test_id = p_test and kind = 'frq' and part = substr(p_slot, 5) and version = vers[n + 1];
  ans := ans || jsonb_build_object('version', vers[n + 1], 'text', left(trim(p_answer), 2000), 'ok', null, 'at', now());
  update apc_progress set results = results || jsonb_build_object(p_slot,
      coalesce(results -> p_slot, '{}') || jsonb_build_object('answers', ans)), updated_at = now()
   where test_id = p_test and student_id = me.student_id;
  return jsonb_build_object('key', it.key_text, 'criteria', it.criteria);
end $$;

-- Free response, step 2: the student scores their own locked answer
create or replace function apc_frq_score(p_token text, p_test text, p_slot text, p_ok boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me record; r apc_progress; ans jsonb; n int; prev boolean;
begin
  select * into me from apc__student(p_token);
  if not apc__is_open(p_test, me.section) then raise exception 'These corrections are not open for your class.'; end if;
  select * into r from apc_progress where test_id = p_test and student_id = me.student_id for update;
  ans := coalesce(r.results -> p_slot -> 'answers', '[]'); n := jsonb_array_length(ans);
  if n = 0 or (ans -> (n - 1) ->> 'ok') is not null or not r.attempt_open then raise exception 'Lock in your answer first.'; end if;
  prev := coalesce((r.results -> p_slot ->> 'correct')::boolean, false);
  ans := jsonb_set(ans, array[(n - 1)::text, 'ok'], to_jsonb(coalesce(p_ok, false)));
  update apc_progress set results = results || jsonb_build_object(p_slot,
      (results -> p_slot) || jsonb_build_object('answers', ans, 'correct', prev or coalesce(p_ok, false))),
      done_now = done_now || to_jsonb(p_slot), updated_at = now()
   where test_id = p_test and student_id = me.student_id;
  perform apc__maybe_close(p_test, me.student_id);
  return apc__state(p_test, me.student_id);
end $$;

-- ---------- teacher functions (teacher password, same as the homework dashboard) ----------
create or replace function apc_t_overview(p_password text, p_test text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tc record; t apc_tests; tests jsonb;
begin
  select * into tc from apc__teacher(p_password);
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'title', title) order by created_at desc), '[]') into tests from apc_tests;
  if p_test is null then select id into p_test from apc_tests order by created_at desc limit 1; end if;
  select * into t from apc_tests where id = p_test;
  if t.id is null then return jsonb_build_object('tests', tests, 'test', null); end if;
  return jsonb_build_object(
    'tests', tests,
    'test', jsonb_build_object('id', t.id, 'title', t.title, 'content', t.content,
      'items', (select jsonb_agg(jsonb_build_object('id', id, 'kind', kind, 'grp', grp, 'part', part, 'version', version) order by kind, grp, ord)
                from apc_items where test_id = t.id)),
    'publish', (select coalesce(jsonb_agg(jsonb_build_object('section', s, 'published_at', p.published_at,
                   'unpublished', coalesce(p.unpublished, true), 'open', apc__is_open(t.id, s)) order by s), '[]')
                from unnest(tc.sections) s left join apc_publish p on p.test_id = t.id and p.section = s),
    'prefill', (select coalesce(jsonb_agg(jsonb_build_object('student_id', f.student_id, 'section', f.section,
                   'missed_mc', to_jsonb(f.missed_mc), 'uploaded_at', f.uploaded_at)), '[]')
                from apc_prefill f where f.test_id = t.id and f.section = any(tc.sections)),
    'progress', (select coalesce(jsonb_agg(jsonb_build_object('student_id', r.student_id, 'name', r.student_name, 'section', r.section,
                   'version', r.version, 'missed_mc', to_jsonb(r.missed_mc), 'missed_frq', to_jsonb(r.missed_frq),
                   'reasons', (select coalesce(jsonb_object_agg(k, v ->> 'reason'), '{}') from jsonb_each(r.work) w(k, v)),
                   'updated_at', r.updated_at) || apc__summary(r)), '[]')
                 from apc_progress r where r.test_id = t.id and r.section = any(tc.sections)));
end $$;

create or replace function apc_t_publish(p_password text, p_test text, p_section text, p_on boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tc record;
begin
  select * into tc from apc__teacher(p_password);
  if not p_section = any(tc.sections) then raise exception 'That is not one of your sections.'; end if;
  if p_on then
    insert into apc_publish (test_id, section, published_at, unpublished) values (p_test, p_section, now(), false)
    on conflict (test_id, section) do update set published_at = now(), unpublished = false;
  else
    update apc_publish set unpublished = true where test_id = p_test and section = p_section;
  end if;
  return apc_t_overview(p_password, p_test);
end $$;

create or replace function apc_t_student(p_password text, p_test text, p_student bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tc record; r apc_progress;
begin
  select * into tc from apc__teacher(p_password);
  select * into r from apc_progress where test_id = p_test and student_id = p_student and section = any(tc.sections);
  if r.test_id is null then raise exception 'No corrections for that student yet.'; end if;
  return jsonb_build_object('name', r.student_name, 'section', r.section, 'version', r.version,
    'missed_mc', to_jsonb(r.missed_mc), 'missed_frq', to_jsonb(r.missed_frq), 'work', r.work,
    'results', r.results, 'slots', r.slots, 'started_at', r.started_at) || apc__summary(r);
end $$;

-- Start a student over (deletes their corrections for this test)
create or replace function apc_t_reset(p_password text, p_test text, p_student bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tc record;
begin
  select * into tc from apc__teacher(p_password);
  delete from apc_progress where test_id = p_test and student_id = p_student and section = any(tc.sections);
  return apc_t_overview(p_password, p_test);
end $$;

-- Give (or take back) the 15 points by hand
create or replace function apc_t_override(p_password text, p_test text, p_student bigint, p_on boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tc record; r apc_progress; sm jsonb;
begin
  select * into tc from apc__teacher(p_password);
  select * into r from apc_progress where test_id = p_test and student_id = p_student and section = any(tc.sections) for update;
  if r.test_id is null then raise exception 'That student has not started yet.'; end if;
  if p_on then
    update apc_progress set passed = true, override = true, completed_at = coalesce(completed_at, now()), updated_at = now()
     where test_id = p_test and student_id = p_student;
  else
    update apc_progress set override = false, passed = false, completed_at = null, updated_at = now()
     where test_id = p_test and student_id = p_student returning * into r;
    sm := apc__summary(r);
    if (sm ->> 'can_retry')::boolean or (sm ->> 'stuck')::boolean then perform apc__evaluate(p_test, p_student); end if;
  end if;
  return apc_t_overview(p_password, p_test);
end $$;

-- ---------- AP Classroom results upload ----------
-- p_rows: [{"student_id": 123, "answers": {"1":"B","2":"-",...}}]. Misses are worked out here from the answer key.
create or replace function apc_t_upload(p_password text, p_test text, p_section text, p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tc record; t apc_tests; row jsonb; sid bigint; missed int[]; n int := 0;
begin
  select * into tc from apc__teacher(p_password);
  if not p_section = any(tc.sections) then raise exception 'That is not one of your sections.'; end if;
  select * into t from apc_tests where id = p_test;
  if t.id is null then raise exception 'Unknown test.'; end if;
  for row in select * from jsonb_array_elements(p_rows) loop
    sid := (row ->> 'student_id')::bigint;
    if not exists (select 1 from aps_students where id = sid and section = p_section) then
      raise exception 'Student % is not in section %.', sid, p_section; end if;
    select coalesce(array_agg((e ->> 'q')::int order by (e ->> 'q')::int), '{}') into missed
      from jsonb_array_elements(t.content -> 'mc') e
     where coalesce(row -> 'answers' ->> (e ->> 'q'), '-') <> (e ->> 'key');
    insert into apc_prefill (test_id, student_id, section, answers, missed_mc, uploaded_at)
    values (p_test, sid, p_section, row -> 'answers', missed, now())
    on conflict (test_id, student_id) do update set section = excluded.section, answers = excluded.answers,
      missed_mc = excluded.missed_mc, uploaded_at = now();
    n := n + 1;
  end loop;
  return apc_t_overview(p_password, p_test) || jsonb_build_object('saved', n);
end $$;

-- Remove an upload for one section (students go back to tapping their own questions)
create or replace function apc_t_upload_clear(p_password text, p_test text, p_section text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tc record;
begin
  select * into tc from apc__teacher(p_password);
  if not p_section = any(tc.sections) then raise exception 'That is not one of your sections.'; end if;
  delete from apc_prefill where test_id = p_test and section = p_section;
  return apc_t_overview(p_password, p_test);
end $$;

-- ---------- daily email ----------
-- Teacher clicks "Create email key" once; the key goes into GitHub as a secret.
create or replace function apc_t_digest_setup(p_password text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tc record; secret text;
begin
  select * into tc from apc__teacher(p_password);
  secret := replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '');
  insert into apc_settings (k, v) values ('digest', jsonb_build_object('secret', secret, 'sections', to_jsonb(tc.sections), 'created_at', now()))
  on conflict (k) do update set v = excluded.v;
  return jsonb_build_object('secret', secret);
end $$;

create or replace function apc_t_digest_status(p_password text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tc record; v jsonb;
begin
  select * into tc from apc__teacher(p_password);
  select s.v into v from apc_settings s where k = 'digest';
  return jsonb_build_object('set_up', v is not null, 'created_at', v ->> 'created_at', 'last_run', v ->> 'last_run');
end $$;

-- Called once a day by the GitHub Action. Returns who finished since the last email, then marks them as sent.
create or replace function apc_digest(p_secret text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare cfg jsonb; secs text[]; done jsonb; retry jsonb;
begin
  select v into cfg from apc_settings where k = 'digest';
  if cfg is null or p_secret is null or cfg ->> 'secret' <> p_secret then raise exception 'Bad email key.'; end if;
  secs := array(select jsonb_array_elements_text(cfg -> 'sections'));
  select coalesce(jsonb_agg(jsonb_build_object('test', t.title, 'section', r.section, 'name', r.student_name,
           'override', r.override) order by t.title, r.section, r.student_name), '[]')
    into done from apc_progress r join apc_tests t on t.id = r.test_id
   where r.passed and r.notified_at is null and not r.is_test and r.section = any(secs);
  select coalesce(jsonb_agg(jsonb_build_object('test', t.title, 'section', r.section, 'name', r.student_name)
           order by t.title, r.section, r.student_name), '[]')
    into retry from apc_progress r join apc_tests t on t.id = r.test_id
   where not r.passed and not r.is_test and r.attempt > 0 and not r.attempt_open and r.section = any(secs) and apc__is_open(r.test_id, r.section);
  update apc_progress set notified_at = now() where passed and notified_at is null and section = any(secs);
  update apc_settings set v = v || jsonb_build_object('last_run', now()) where k = 'digest';
  return jsonb_build_object('finished', done, 'retrying', retry);
end $$;

-- ---------- permissions ----------
revoke all on function apc__evaluate(text, bigint) from public, anon, authenticated;
revoke all on function apc__need(int), apc__is_open(text, text), apc__frq_versions(text), apc__summary(apc_progress),
  apc__maybe_close(text, bigint), apc__state(text, bigint) from public, anon, authenticated;
grant execute on function
  apc_student_home(text), apc_get(text, text), apc_start(text, text, text, int[], text[]),
  apc_set_frq(text, text, text, text[]), apc_restart(text, text),
  apc_save_work(text, text, text, text, text, text), apc_reassess(text, text), apc_submit_mc(text, text, jsonb),
  apc_frq_lock(text, text, text, text), apc_frq_score(text, text, text, boolean),
  apc_t_overview(text, text), apc_t_publish(text, text, text, boolean), apc_t_student(text, text, bigint),
  apc_t_reset(text, text, bigint), apc_t_override(text, text, bigint, boolean),
  apc_t_upload(text, text, text, jsonb), apc_t_upload_clear(text, text, text),
  apc_t_digest_setup(text), apc_t_digest_status(text), apc_digest(text)
to anon, authenticated;
