-- =====================================================================
-- 52: Family updates (Homework → 👪 Family updates on the teacher dashboard)
-- Parent/guardian emails you paste in, a log of the updates you opened or exported, and the numbers each email needs
-- that aren't in the gradebook data: released Test mode scores, the latest test-corrections status (with that test's score),
-- skills to review, and the student's parent-view link if they've made one.
-- Structure only: no student or parent data in this file. Each teacher sees only the students in her own classes.
-- Paste into Supabase → SQL Editor → Run. Safe to re-run.
-- =====================================================================
create table if not exists aps_family_contacts (
  student_id  int primary key references aps_students(id) on delete cascade,
  emails      text[] not null default '{}',
  updated_at  timestamptz not null default now()
);
alter table aps_family_contacts add column if not exists pronouns text check (pronouns in ('he', 'she', 'they'));   -- for {they}/{their} in the email
create table if not exists aps_family_updates (
  id          bigserial primary key,
  student_id  int not null references aps_students(id) on delete cascade,
  sent_at     timestamptz not null default now(),
  kind        text not null check (kind in ('on_track', 'behind')),
  how         text not null default 'outlook' check (how in ('outlook', 'flow'))   -- opened as an Outlook draft, or exported for Power Automate
);
create index if not exists aps_family_updates_student on aps_family_updates(student_id, sent_at desc);
alter table aps_family_contacts enable row level security;
alter table aps_family_updates enable row level security;
revoke all on aps_family_contacts, aps_family_updates from anon, authenticated;

-- Corrections made from a Test mode test can name it here, so the email can use that test's exact score.
do $$ begin
  if to_regclass('public.apc_tests') is not null then alter table apc_tests add column if not exists tm_test text; end if;
end $$;

-- One student's extra numbers (called only from aps_t_family below). Each piece is optional: if a feature
-- (Test mode, corrections, skills) isn't set up in this project, that piece just comes back empty.
create or replace function aps__family_extra(p_student int, p_section text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare out jsonb := '{}'; v jsonb; ct record; pct numeric; approx boolean := false; st text;
begin
  -- parent-view link the student made ("Get parent link" on their Home page)
  begin execute 'select to_jsonb(key) from aps_parent_links where student_id = $1 limit 1' into v using p_student;
        out := out || jsonb_build_object('parent_key', v);
  exception when others then null; end;
  -- Test mode scores you've released to the student's class
  begin
    select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'title', x.title, 'score', tm__score(a.id), 'possible', tm__possible_att(a.id), 'at', a.submitted_at)
             order by a.submitted_at), '[]') into v
      from tm_attempts a join tm_tests x on x.id = a.test_id
      join tm_windows w on w.test_id = a.test_id and w.section = a.section and w.released
     where a.student_id = p_student and a.status = 'submitted';
    out := out || jsonb_build_object('tests', v);
  exception when others then null; end;
  -- the latest test corrections published for the student's class, and the score on that test
  begin
    select t.id, t.title, t.tm_test, p.published_at into ct
      from apc_publish p join apc_tests t on t.id = p.test_id
     where p.section = p_section and not p.unpublished order by p.published_at desc limit 1;
    if ct.id is not null then
      select case when r.passed or r.override then 'finished' when r.test_id is not null then 'started' else 'not_started' end into st
        from (select 1) one left join apc_progress r on r.test_id = ct.id and r.student_id = p_student;
      pct := null;
      if ct.tm_test is not null then      -- exact: the Test mode score, once released
        select 100 * tm__score(a.id) / nullif(tm__possible_att(a.id), 0) into pct
          from tm_attempts a join tm_windows w on w.test_id = a.test_id and w.section = a.section and w.released
         where a.test_id = ct.tm_test and a.student_id = p_student and a.status = 'submitted';
      end if;
      if pct is null then                  -- AP Classroom tests: from the skills data (43_skills_results), so close but not exact
        begin execute 'select 100 * sum(earned) / nullif(sum(possible), 0) from aps_skill_results where student_id = $1 and test_id = $2'
                into pct using p_student, ct.id; approx := pct is not null; exception when others then null; end;
      end if;
      out := out || jsonb_build_object('corr', jsonb_build_object('id', ct.id, 'title', ct.title, 'status', st,
               'open', (select apc__is_open(ct.id, p_section)), 'pct', round(pct, 1), 'approx', approx));
    end if;
  exception when others then null; end;
  -- skills from the Skills card (status "practice" = still needs work); the page emails the two weakest of those
  begin execute 'select coalesce(jsonb_agg(jsonb_build_object(''label'', e->>''label'', ''topic'', e->>''topic'', ''pct'', (e->>''pct'')::numeric, ''status'', e->>''status'')), ''[]'')
                   from jsonb_array_elements(aps__skills_for($1)) e'
          into v using p_student;
        out := out || jsonb_build_object('skills', v);
  exception when others then null; end;
  return out;
end $$;
revoke all on function aps__family_extra(int, text) from public, anon, authenticated;

-- Your students (active, not test students) with parent emails, last update, and the extra numbers
create or replace function aps_t_family(p_password text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare t int;
begin
  t := aps_teacher_check(p_password);
  return coalesce((select jsonb_agg(jsonb_build_object('id', st.id,
      'emails', coalesce(to_jsonb(c.emails), '[]'), 'pronouns', c.pronouns,
      'last_at', (select max(u.sent_at) from aps_family_updates u where u.student_id = st.id),
      'last_kind', (select u.kind from aps_family_updates u where u.student_id = st.id order by u.sent_at desc limit 1)) || aps__family_extra(st.id, st.section))
    from aps_students st join aps_sections se on se.id = st.section and se.teacher_id = t
    left join aps_family_contacts c on c.student_id = st.id
    where st.active and not st.is_test), '[]');
end $$;

-- Save parent emails and/or pronouns for several students at once: [{"id": 12, "emails": ["a@x.org"], "pronouns": "she"}, ...].
-- A key that's left out is left as it was; an empty email list removes the emails.
create or replace function aps_t_family_save(p_password text, p_rows jsonb) returns int
language plpgsql security definer set search_path = public as $$
declare t int; r jsonb; sid int; ems text[]; n int := 0;
begin
  t := aps_teacher_check(p_password);
  if jsonb_typeof(p_rows) = 'string' then p_rows := (p_rows #>> '{}')::jsonb; end if;   -- rows sent as a JSON string
  for r in select * from jsonb_array_elements(coalesce(p_rows, '[]')) loop
    sid := (r->>'id')::int;
    if not exists (select 1 from aps_students st join aps_sections se on se.id = st.section where st.id = sid and se.teacher_id = t) then
      raise exception 'That student is not in one of your classes.'; end if;
    insert into aps_family_contacts(student_id) values (sid) on conflict do nothing;
    if r ? 'emails' then
      select coalesce(array_agg(distinct lower(trim(e))), '{}') into ems
        from jsonb_array_elements_text(coalesce(r->'emails', '[]')) e where trim(e) ~* '^[^@\s;,]+@[^@\s;,]+\.[^@\s;,]+$';
      update aps_family_contacts set emails = ems, updated_at = now() where student_id = sid;
    end if;
    if r ? 'pronouns' then
      update aps_family_contacts set pronouns = case when lower(r->>'pronouns') in ('he', 'she', 'they') then lower(r->>'pronouns') end, updated_at = now() where student_id = sid;
    end if;
    delete from aps_family_contacts where student_id = sid and cardinality(emails) = 0 and pronouns is null;
    n := n + 1;
  end loop;
  return n;
end $$;

-- Log updates you opened in Outlook or exported for Power Automate: [{"id": 12, "kind": "behind", "how": "outlook"}, ...]
create or replace function aps_t_family_sent(p_password text, p_rows jsonb) returns int
language plpgsql security definer set search_path = public as $$
declare t int; n int;
begin
  t := aps_teacher_check(p_password);
  if jsonb_typeof(p_rows) = 'string' then p_rows := (p_rows #>> '{}')::jsonb; end if;
  insert into aps_family_updates(student_id, kind, how)
    select (r->>'id')::int, r->>'kind', coalesce(r->>'how', 'outlook') from jsonb_array_elements(coalesce(p_rows, '[]')) r
     where exists (select 1 from aps_students st join aps_sections se on se.id = st.section where st.id = (r->>'id')::int and se.teacher_id = t)
       and r->>'kind' in ('on_track', 'behind');
  get diagnostics n = row_count;
  return n;
end $$;

revoke all on function aps_t_family(text), aps_t_family_save(text, jsonb), aps_t_family_sent(text, jsonb) from public;
grant execute on function aps_t_family(text), aps_t_family_save(text, jsonb), aps_t_family_sent(text, jsonb) to anon, authenticated;
select 'Family updates are ready' as status;
