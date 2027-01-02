-- =====================================================================
-- 54: Extra time on tests (IEP / 504 accommodations).
-- On Roster & PINs, set a student's test time to 1.5× or 2× (or 1.25×). When that student starts any Test mode test,
-- their timer is stretched automatically: an 85-minute test becomes 128 minutes at 1.5×, 170 at 2×.
-- The extra shows on the Live page as "+43" next to their time, like time you add by hand.
-- Only affects tests started after the setting is saved. Structure only: no student data in this file.
-- Paste into Supabase → SQL Editor → Run. Safe to re-run.
-- =====================================================================
create table if not exists tm_accom (
  student_id  int primary key references aps_students(id) on delete cascade,
  time_mult   numeric not null check (time_mult in (1.25, 1.5, 2)),
  updated_at  timestamptz not null default now()
);
alter table tm_accom enable row level security;
revoke all on tm_accom from anon, authenticated;

-- Runs as each attempt is created (tm_start sets deadline = now + the test's minutes): stretch it by the student's multiplier
create or replace function tm__accom_apply() returns trigger
language plpgsql security definer set search_path = public as $$
declare m numeric; base numeric; extra int;
begin
  select time_mult into m from tm_accom where student_id = new.student_id;
  if m is null or m <= 1 or new.deadline is null then return new; end if;
  base := extract(epoch from (new.deadline - coalesce(new.started_at, now()))) / 60;
  if base <= 0 then return new; end if;
  extra := ceil(base * (m - 1));
  new.deadline := new.deadline + make_interval(mins => extra);
  new.extra_min := coalesce(new.extra_min, 0) + extra;
  return new;
end $$;
drop trigger if exists tm_accom_apply on tm_attempts;
create trigger tm_accom_apply before insert on tm_attempts for each row execute function tm__accom_apply();

-- Teacher: your students' settings, as {"student id": multiplier}
create or replace function aps_t_accom(p_password text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare t int;
begin
  t := aps_teacher_check(p_password);
  return coalesce((select jsonb_object_agg(a.student_id::text, a.time_mult)
    from tm_accom a join aps_students st on st.id = a.student_id join aps_sections se on se.id = st.section
    where se.teacher_id = t), '{}');
end $$;

-- Teacher: set one student's test time (1 or null = standard time)
create or replace function aps_t_accom_set(p_password text, p_student int, p_mult numeric) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t int;
begin
  t := aps_teacher_check(p_password);
  if not exists (select 1 from aps_students st join aps_sections se on se.id = st.section where st.id = p_student and se.teacher_id = t) then
    raise exception 'That student is not in one of your classes.'; end if;
  if p_mult is null or p_mult <= 1 then delete from tm_accom where student_id = p_student;
  elsif p_mult not in (1.25, 1.5, 2) then raise exception 'Pick standard, 1.25×, 1.5× or 2× time.';
  else insert into tm_accom(student_id, time_mult) values (p_student, p_mult)
         on conflict (student_id) do update set time_mult = excluded.time_mult, updated_at = now(); end if;
  return aps_t_accom(p_password);
end $$;

revoke all on function tm__accom_apply() from public, anon, authenticated;
revoke all on function aps_t_accom(text), aps_t_accom_set(text, int, numeric) from public;
grant execute on function aps_t_accom(text), aps_t_accom_set(text, int, numeric) to anon, authenticated;
select 'Extra time is ready: set it on Roster & PINs' as status;
