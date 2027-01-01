-- =====================================================================
-- 53: "Forgot your PIN?" on the student login screen.
-- A request is saved here, and Supabase immediately emails YOU a short, machine-readable message through Resend
-- (Resend's free plan can only send to your own address). Your "AP Stats PIN requests" Power Automate flow sees that
-- message in your Inbox and sends the student their PIN from your school account, to the school email on file for them.
-- Requests also show on your Today page.
--
-- BEFORE RUNNING: fill in the three lines marked PASTE below (teacher password, Resend API key, the email you signed up
-- to Resend with). They're saved in Supabase, never in GitHub. Leave them as they are to turn on the request log only.
-- Paste into Supabase → SQL Editor → Run. Safe to re-run (a new run makes a new secret code: update your flow with it).
-- =====================================================================
create extension if not exists pg_net;

create table if not exists aps_pin_settings (
  teacher_id  int primary key references aps_teachers(id) on delete cascade,
  resend_key  text not null,
  to_email    text not null,             -- where Resend sends the request (your inbox)
  code        text not null,             -- secret code in the subject, so your flow only acts on real requests
  updated_at  timestamptz not null default now()
);
create table if not exists aps_pin_requests (
  id            bigserial primary key,
  student_id    int not null references aps_students(id) on delete cascade,
  requested_at  timestamptz not null default now(),
  outcome       text not null,           -- 'sent' (handed to Resend), 'no_email', 'not_set_up', 'too_many', 'repeat'
  net_id        bigint                   -- pg_net request id (to check Resend's answer)
);
create index if not exists aps_pin_requests_student on aps_pin_requests(student_id, requested_at desc);
alter table aps_pin_settings enable row level security;
alter table aps_pin_requests enable row level security;
revoke all on aps_pin_settings, aps_pin_requests from anon, authenticated;

-- Student login screen: "Forgot your PIN?" ('sent' tells the page whether to say "check your email" or "ask your teacher")
create or replace function aps_pin_request(p_student int) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare s aps_students; t int; cfg aps_pin_settings; outc text; nid bigint; subj text;
begin
  select * into s from aps_students where id = p_student and active and not is_test;
  if s.id is null then raise exception 'Pick your name again.'; end if;
  select se.teacher_id into t from aps_sections se where se.id = s.section;
  select * into cfg from aps_pin_settings where teacher_id = t;
  if exists (select 1 from aps_pin_requests where student_id = s.id and requested_at > now() - interval '15 minutes' and outcome = 'sent') then outc := 'repeat';
  elsif (select count(*) from aps_pin_requests where requested_at > now() - interval '1 hour') >= 40 then outc := 'too_many';
  elsif cfg.teacher_id is null then outc := 'not_set_up';
  elsif coalesce(s.email, '') !~* '^[^@\s|]+@[^@\s|]+\.[^@\s|]+$' then outc := 'no_email';
  else
    subj := format('APS-PIN|%s|%s|%s|%s', cfg.code, lower(s.email), s.pin, regexp_replace(s.first, '[|]', '', 'g'));
    select net.http_post(url := 'https://api.resend.com/emails',
        body := jsonb_build_object('from', 'AP Stats PINs <onboarding@resend.dev>', 'to', jsonb_build_array(cfg.to_email), 'subject', subj,
                  'text', 'Automatic PIN request from the AP Stats site. Your Power Automate flow sends the PIN to the student and files this email away.'),
        headers := jsonb_build_object('Authorization', 'Bearer ' || cfg.resend_key, 'Content-Type', 'application/json')) into nid;
    outc := 'sent';
  end if;
  insert into aps_pin_requests(student_id, outcome, net_id) values (s.id, outc, nid);
  return jsonb_build_object('ok', true, 'sent', outc in ('sent', 'repeat'));
end $$;
revoke all on function aps_pin_request(int) from public;
grant execute on function aps_pin_request(int) to anon, authenticated;

-- Today page: the last 14 days of requests from your students, with Resend's answer when there is one
create or replace function aps_t_pin_requests(p_password text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare t int; out jsonb;
begin
  t := aps_teacher_check(p_password);
  select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'student', st.id, 'first', st.first, 'last', st.last, 'section', st.section,
           'at', r.requested_at, 'outcome', r.outcome, 'net_id', r.net_id) order by r.requested_at desc), '[]') into out
    from aps_pin_requests r join aps_students st on st.id = r.student_id join aps_sections se on se.id = st.section
   where se.teacher_id = t and r.requested_at > now() - interval '14 days';
  begin   -- Resend's answer (pg_net keeps responses for a few hours)
    select coalesce(jsonb_agg(case when x ? 'net_id' and (x->>'net_id') is not null then x || coalesce((select jsonb_build_object('http', h.status_code)
                    from net._http_response h where h.id = (x->>'net_id')::bigint), '{}') else x end), '[]') into out
      from jsonb_array_elements(out) x;
  exception when others then null; end;
  return jsonb_build_object('set_up', exists (select 1 from aps_pin_settings where teacher_id = t), 'requests', out);
end $$;
revoke all on function aps_t_pin_requests(text) from public;
grant execute on function aps_t_pin_requests(text) to anon, authenticated;

-- Your settings (from the three PASTE lines)
do $$
declare
  pw   text := 'PASTE-YOUR-TEACHER-PASSWORD-HERE';
  rkey text := 'PASTE-YOUR-RESEND-API-KEY-HERE';           -- starts with re_
  mail text := 'PASTE-THE-EMAIL-YOU-SIGNED-UP-TO-RESEND-WITH';
  t int; code text;
begin
  if pw like 'PASTE-%' or rkey like 'PASTE-%' or mail like 'PASTE-%' then
    raise notice 'Settings not filled in: requests are logged on your Today page, but no PINs are sent yet.'; return;
  end if;
  t := aps_teacher_check(pw);
  if rkey !~ '^re_' then raise exception 'That does not look like a Resend API key (it should start with re_).'; end if;
  code := substr(replace(gen_random_uuid()::text, '-', ''), 1, 10);
  insert into aps_pin_settings(teacher_id, resend_key, to_email, code) values (t, rkey, lower(trim(mail)), code)
    on conflict (teacher_id) do update set resend_key = excluded.resend_key, to_email = excluded.to_email, code = excluded.code, updated_at = now();
  raise notice 'PIN requests are on. Your secret code for the flow is: %', code;
end $$;
select teacher_id, to_email, code as secret_code_for_your_flow from aps_pin_settings;
