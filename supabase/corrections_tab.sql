-- =====================================================================
-- 24 · Test corrections tab + parent status (Nov 30)
-- Adds two read-only functions; changes nothing else. Run after the test corrections setup. Safe to re-run.
-- =====================================================================

-- Every test published to this student's class (open or closed), newest first, with the student's status
create or replace function apc__list_for(p_student bigint, p_section text) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', x.id, 'title', x.title, 'open', apc__is_open(x.id, p_section), 'published_at', p.published_at,
           'status', case when r.test_id is null then 'not_started' else apc__summary(r) ->> 'status' end)
         order by p.published_at desc), '[]')
    from apc_tests x
    join apc_publish p on p.test_id = x.id and p.section = p_section and not p.unpublished
    left join apc_progress r on r.test_id = x.id and r.student_id = p_student
$$;
revoke all on function apc__list_for(bigint, text) from public, anon, authenticated;

-- Student: all of my test corrections (for the "Test corrections" tab)
create or replace function apc_student_all(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me record;
begin
  select * into me from apc__student(p_token);
  return jsonb_build_object('tests', apc__list_for(me.student_id, me.section));
end $$;

-- Parent (view-only link): status only — no questions, answers or feedback
create or replace function apc_parent_status(p_key text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s aps_students;
begin
  select st.* into s from aps_parent_links l join aps_students st on st.id = l.student_id where l.key = p_key and st.active;
  if s.id is null then return jsonb_build_object('tests', '[]'::jsonb); end if;
  return jsonb_build_object('tests', (select coalesce(jsonb_agg(jsonb_build_object('title', e->>'title', 'open', e->'open', 'status', e->>'status')), '[]')
                                        from jsonb_array_elements(apc__list_for(s.id, s.section)) e));
end $$;

grant execute on function apc_student_all(text), apc_parent_status(text) to anon, authenticated;
