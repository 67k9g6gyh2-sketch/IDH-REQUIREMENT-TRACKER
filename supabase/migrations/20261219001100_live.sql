-- Live dashboard for the Training Officer (and Training Core, residents, evaluators):
--   1. dates follow the department's time zone (Asia/Manila), not UTC;
--   2. the grid counts "so far" by windows that have opened (the current month included) plus anything done ahead of
--      time, so a Mini-CEX finished in M1 shows 1/1 instead of 0/0; cancelled requirement rows no longer inflate totals; rules keep the
--      department's order; rules still unresolved are listed instead of silently missing;
--   3. a recent-activity feed (who did what, when; never scores, feedback, notes or patient details);
--   4. change signals over Supabase Realtime (private Broadcast channels authorised by RLS). A signal carries no
--      record content, only "this kind of record changed for this resident"; the screen then re-reads through the
--      normal permission-checked API.

-- ---------------------------------------------------------------- 1. department time zone
do $$ begin
  execute format('alter database %I set timezone to %L', current_database(), 'Asia/Manila');
end $$;
-- API requests run as these roles; PostgREST applies their settings on each request, so the change is immediate.
alter role authenticated set timezone to 'Asia/Manila';
alter role anon set timezone to 'Asia/Manila';
set timezone to 'Asia/Manila';

-- ---------------------------------------------------------------- 2. grid
-- Display order of the requirement grid (the order the forms are listed in the program, not alphabetical).
create or replace function app.rule_order(p_activity text) returns int
language sql immutable set search_path = '' as $$
  select coalesce(array_position(array['minicex', 'cbd', 'dops', 'omt', 'reflection', 'msf', 'long_exam', 'short_exam',
                                       'osce_oral', 'rite', 'conference'], p_activity), 99)
$$;

-- Training month (M1..M12) of a date within an academic year.
create or replace function app.training_month(p_ay uuid, p_on date default current_date) returns int
language sql stable security definer set search_path = '' as $$
  select case when p_on < ay.starts_on or p_on > ay.ends_on then null
              else (extract(year from age(p_on, ay.starts_on)) * 12 + extract(month from age(p_on, ay.starts_on)))::int + 1 end
  from app.academic_years ay where ay.id = p_ay
$$;

create or replace function public.officer_grid(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql stable security invoker set search_path = '' as $$
declare me uuid := app.require_me(); ay uuid := coalesce((p->>'academic_year_id')::uuid, app.current_ay());
        mentees_only boolean := not app.is_officer(); today date := current_date;
begin
  if not (app.is_officer() or app.has_role('training_core')) then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  return jsonb_build_object(
    'generated_at', now(),
    'today', today,
    'training_month', app.training_month(ay, today),
    'academic_year', (select jsonb_build_object('id', id, 'label', label, 'starts_on', starts_on, 'ends_on', ends_on)
                      from app.academic_years where id = ay),
    'scope', case when mentees_only then 'mentees' else 'department' end,
    'rules', coalesce((select jsonb_agg(jsonb_build_object('code', rr.code, 'label', rr.label, 'status', rr.status,
                                                           'activity', rr.activity)
                                        order by app.rule_order(rr.activity), rr.code)
                       from app.requirement_rules rr join app.rulesets rs on rs.id = rr.ruleset_id
                       where rs.status in ('active', 'draft')
                         and exists (select 1 from app.requirements q where q.rule_id = rr.id and q.academic_year_id = ay)), '[]'::jsonb),
    'unresolved_rules', coalesce((select jsonb_agg(jsonb_build_object('code', rr.code, 'label', rr.label, 'note', rr.note)
                                                   order by app.rule_order(rr.activity), rr.code)
                       from app.requirement_rules rr join app.rulesets rs on rs.id = rr.ruleset_id
                       where rs.status in ('active', 'draft') and rr.status = 'unresolved'), '[]'::jsonb),
    'residents', coalesce((select jsonb_agg(res order by res->>'name') from (
      select jsonb_build_object('id', pe.id, 'name', pe.full_name, 'year_level', y.year_level, 'section', y.section,
        'cells', coalesce((select jsonb_object_agg(code, cell) from (
            select rr.code, jsonb_build_object(
              -- required so far = windows opened by today (the current month included) plus anything done ahead of time
              'so_far', count(*) filter (where (q.status = 'open' and q.period_start <= today) or q.status = 'completed'),
              'done_so_far', count(*) filter (where q.status = 'completed'),
              -- open in the current window, not yet late
              'this_month_open', count(*) filter (where q.status = 'open' and today between q.period_start and q.due_on),
              'overdue', count(*) filter (where q.status = 'open' and q.due_on < today),
              'done', count(*) filter (where q.status = 'completed'),
              'year', count(*) filter (where q.status in ('open', 'completed')),
              'exempt', count(*) filter (where q.status = 'exempt'),
              -- kept for older clients: windows whose due date has passed
              'due', count(*) filter (where q.status in ('open', 'completed') and q.due_on <= today),
              'done_due', count(*) filter (where q.status = 'completed' and q.due_on <= today)) cell
            from app.requirements q join app.requirement_rules rr on rr.id = q.rule_id
            where q.resident_id = pe.id and q.academic_year_id = ay
              and (p->>'month_no' is null or q.month_no = (p->>'month_no')::int)
            group by rr.code) c), '{}'::jsonb),
        'below_mpl', (select count(*) from app.assessments a where a.resident_id = pe.id and a.outcome = 'below_mpl'
                        and a.released_at is not null),
        'last_activity_at', greatest(
            (select max(e.at) from app.assessment_events e join app.assessments a on a.id = e.assessment_id where a.resident_id = pe.id),
            (select max(greatest(s.submitted_at, s.reviewed_at)) from app.resident_submissions s where s.resident_id = pe.id)),
        'rotation', (select ar.name from app.rotation_assignments ra join app.rotation_areas ar on ar.code = ra.area_code
                     where ra.id = app.rotation_on(pe.id, today))) res
      from app.resident_year_levels y join app.people pe on pe.id = y.resident_id
      where y.academic_year_id = ay and pe.active
        and (p->>'year_level' is null or y.year_level = (p->>'year_level')::int)
        and (p->>'section' is null or y.section = p->>'section')
        and (p->>'area_code' is null or exists (select 1 from app.rotation_assignments ra where ra.resident_id = pe.id
             and ra.area_code = p->>'area_code' and ra.status = 'active' and today between ra.starts_on and ra.ends_on))
        and app.can_oversee(pe.id)) z), '[]'::jsonb),
    'workload', coalesce((select jsonb_agg(w order by (w->>'pending')::int desc) from (
        select jsonb_build_object('evaluator', pe.full_name, 'evaluator_id', pe.id,
          'pending', count(*) filter (where a.status = 'requested'),
          'in_progress', count(*) filter (where a.status in ('accepted', 'in_progress', 'draft')),
          'overdue', count(*) filter (where a.status in ('requested', 'accepted', 'in_progress') and a.due_on < today),
          'oldest_days', max(today - (a.created_at at time zone 'Asia/Manila')::date)) w
        from app.assessments a join app.people pe on pe.id = a.evaluator_id
        where a.status in ('requested', 'accepted', 'in_progress', 'draft')
          and (p->>'evaluator_id' is null or a.evaluator_id = (p->>'evaluator_id')::uuid)
          and app.can_oversee(a.resident_id)
        group by pe.id, pe.full_name) z), '[]'::jsonb),
    'unassigned', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'request_code', a.request_code, 'status', a.status,
          'resident', (select full_name from app.people where id = a.resident_id), 'title', t.title, 'reason', a.decline_reason,
          'row_version', a.row_version) order by a.updated_at)
        from app.assessments a join app.templates t on t.code = a.template_code
        where a.status in ('declined', 'expired') and a.updated_at > now() - interval '60 days'
          and app.can_oversee(a.resident_id)
          and not exists (select 1 from app.assessments b where b.requirement_id = a.requirement_id and b.id <> a.id
                          and b.created_at > a.created_at)), '[]'::jsonb),
    'delays', jsonb_build_object(
      'evaluator', (select count(*) from app.assessments a where a.status in ('requested', 'accepted', 'in_progress', 'signed')
                    and a.due_on < today and app.can_oversee(a.resident_id)),
      'resident', (select count(*) from app.requirements q where q.status = 'open' and q.due_on < today
                   and q.academic_year_id = ay and app.can_oversee(q.resident_id)
                   and not exists (select 1 from app.assessments a where a.requirement_id = q.id
                                   and a.status not in ('declined', 'expired', 'cancelled')))
                  + (select count(*) from app.assessments a where a.status in ('returned', 'released')
                     and a.updated_at < now() - interval '7 days' and app.can_oversee(a.resident_id))),
    'overdue_signatures', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'request_code', a.request_code,
          'evaluator', (select full_name from app.people where id = a.evaluator_id),
          'resident', (select full_name from app.people where id = a.resident_id), 'due_on', a.due_on, 'status', a.status)
          order by a.due_on)
        from app.assessments a where a.status in ('accepted', 'in_progress', 'signed') and a.due_on < today
          and app.can_oversee(a.resident_id)), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------- 3. recent activity
-- Who did what and when, for residents the caller oversees. Never scores, feedback, notes, reasons or case details.
create or replace function public.officer_activity(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare me uuid := app.require_me(); lim int := greatest(1, least(coalesce((p->>'limit')::int, 25), 100));
begin
  if not (app.is_officer() or app.has_role('training_core')) then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('at', z.at, 'kind', z.kind, 'action', z.action, 'actor', z.actor,
                                                       'resident', z.resident, 'resident_id', z.resident_id, 'title', z.title,
                                                       'request_code', z.request_code, 'link', z.link) order by z.at desc)
    from (
      select * from (
        select e.at, 'assessment' kind, e.action, ac.full_name actor, rp.full_name resident, a.resident_id, t.title,
               a.request_code, '#/item/' || a.id link
        from app.assessment_events e join app.assessments a on a.id = e.assessment_id
          join app.templates t on t.code = a.template_code join app.people rp on rp.id = a.resident_id
          left join app.people ac on ac.id = e.actor_id
        where e.at > now() - interval '30 days' and e.action <> 'case_selected' and app.can_oversee(a.resident_id)
        union all
        select s.submitted_at, 'submission', 'submitted', rp.full_name, rp.full_name, s.resident_id, t.title, null, null
        from app.resident_submissions s join app.templates t on t.code = s.template_code join app.people rp on rp.id = s.resident_id
        where s.submitted_at > now() - interval '30 days' and app.can_oversee(s.resident_id)
        union all
        select s.reviewed_at, 'submission', 'reviewed', rv.full_name, rp.full_name, s.resident_id, t.title, null, null
        from app.resident_submissions s join app.templates t on t.code = s.template_code join app.people rp on rp.id = s.resident_id
          left join app.people rv on rv.id = s.reviewer_id
        where s.reviewed_at > now() - interval '30 days' and app.can_oversee(s.resident_id)
        union all
        select l.at, 'contract', 'certified', ac.full_name, rp.full_name, c.resident_id, t.title, null, null
        from app.audit_log l join app.contracts c on c.id::text = l.entity_id join app.templates t on t.code = c.template_code
          join app.people rp on rp.id = c.resident_id left join app.people ac on ac.id = l.actor_id
        where l.action = 'certify_contract' and l.at > now() - interval '30 days' and app.can_oversee(c.resident_id)
        union all
        select l.at, 'exam', 'exam_entered', ac.full_name, rp.full_name, x.resident_id, case x.exam_kind when 'long_exam' then 'Long exam' when 'short_exam' then 'Short exam'
                                                                                      when 'rite' then 'RITE' else 'OSCE / oral exam' end, null, null
        from app.audit_log l join app.exam_results x on x.id::text = l.entity_id
          join app.people rp on rp.id = x.resident_id left join app.people ac on ac.id = l.actor_id
        where l.action = 'enter_exam' and l.at > now() - interval '30 days' and app.can_oversee(x.resident_id)
      ) u order by at desc limit lim) z), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------- 4. live change signals
-- One signal per topic, kind and resident per transaction (a bulk change sends a handful, not one per row).
create or replace function app.live_emit(p_topic text, p_event text, p_payload jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare sent text := coalesce(current_setting('app.live_sent', true), '');
        k text := '|' || p_topic || '/' || p_event || '/' || coalesce(p_payload->>'resident_id', '') || '|';
begin
  if p_topic is null or position(k in sent) > 0 then return; end if;
  perform set_config('app.live_sent', sent || k, true);
  if to_regprocedure('realtime.send(jsonb,text,text,boolean)') is null then return; end if;  -- no Realtime (plain Postgres)
  begin
    perform realtime.send(p_payload, p_event, p_topic, true);
  exception when others then
    null;  -- a live signal must never block or undo a write; screens also re-read on a timer
  end;
end $$;

-- Trigger arguments: first = how to find the resident ('<column>', 'contract' via contract_id, '-' none, 'personal' =
-- no department signal); the rest = person columns whose owners get a personal signal.
create or replace function app.live_trigger() returns trigger
language plpgsql security definer set search_path = '' as $$
declare r jsonb := to_jsonb(coalesce(new, old)); o jsonb := case when tg_op = 'UPDATE' then to_jsonb(old) end;
        how text := tg_argv[0]; res uuid; i int; v text; payload jsonb;
begin
  res := case how when 'contract' then (select c.resident_id from app.contracts c where c.id = (r->>'contract_id')::uuid)
                  when '-' then null when 'personal' then null else (r->>how)::uuid end;
  payload := jsonb_build_object('kind', tg_table_name, 'resident_id', res);
  if how <> 'personal' then perform app.live_emit('dept', 'change', payload); end if;
  if res is not null then perform app.live_emit('person:' || res, 'change', payload - 'resident_id'); end if;
  for i in 1 .. coalesce(tg_nargs - 1, 0) loop
    foreach v in array array[r->>tg_argv[i], o->>tg_argv[i]] loop
      if v is not null and v is distinct from res::text then
        perform app.live_emit('person:' || v, 'change', jsonb_build_object('kind', tg_table_name));
      end if;
    end loop;
  end loop;
  return null;
end $$;

do $$
declare t record;
begin
  for t in select * from (values
      ('assessments', array['resident_id', 'evaluator_id']),
      ('requirements', array['resident_id']),
      ('resident_submissions', array['resident_id', 'reviewer_id']),
      ('contracts', array['resident_id']),
      ('contract_entries', array['contract', 'certified_by']),
      ('contract_signoffs', array['contract', 'person_id']),
      ('exam_results', array['resident_id']),
      ('dops_teaching', array['resident_id', 'teacher_id']),
      ('msf_campaigns', array['-', 'subject_id', 'reviewer_id']),
      ('msf_invitations', array['-', 'respondent_id']),
      ('msf_responses', array['-']),                 -- never signals the subject: response timing stays private
      ('rotation_assignments', array['resident_id', 'supervisor_id']),
      ('supervision', array['resident_id', 'supervisor_id']),
      ('resident_year_levels', array['resident_id']),
      ('role_assignments', array['-', 'person_id']),
      ('notifications', array['personal', 'person_id'])) as x(tbl, args)
  loop
    execute format('drop trigger if exists live_signal on app.%I', t.tbl);
    execute format('create trigger live_signal after insert or update or delete on app.%I for each row execute function app.live_trigger(%s)',
                   t.tbl, (select string_agg(quote_literal(a), ', ') from unnest(t.args) a));
  end loop;
end $$;

-- Who may listen: a person to their own topic; the Training Officer and Training Core to the department topic.
-- (Training Core then re-reads only their assigned residents; the signal itself holds no record content.)
create or replace function app.install_live_policy() returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if to_regclass('realtime.messages') is null then return false; end if;   -- plain Postgres: nothing to authorise
  execute 'drop policy if exists "portfolio live: receive" on realtime.messages';
  execute $p$create policy "portfolio live: receive" on realtime.messages for select to authenticated using (
    realtime.messages.extension = 'broadcast' and (
      (select realtime.topic()) = 'person:' || (select app.me())::text
      or ((select realtime.topic()) = 'dept' and ((select app.is_officer()) or (select app.has_role('training_core'))))))$p$;
  return true;
end $$;
select app.install_live_policy();

-- ---------------------------------------------------------------- grants (as in 000900)
revoke execute on all functions in schema public from public;
revoke execute on all functions in schema public from anon;
grant execute on all functions in schema public to authenticated;
revoke execute on all functions in schema app from public;
revoke execute on all functions in schema app from anon;
grant execute on all functions in schema app to authenticated;
revoke execute on function app.live_emit(text, text, jsonb) from authenticated;
revoke execute on function app.install_live_policy() from authenticated;
