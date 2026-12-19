-- Home screens, Training Officer grid, requirement generation and administration.

-- Bind an invited person to their auth account when the account is created (invite link or admin creation).
create or replace function app.bind_auth_user() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  update app.people set user_id = new.id, activated_at = coalesce(activated_at, now())
   where lower(email) = lower(new.email) and user_id is null;
  return new;
end $$;
drop trigger if exists bind_people_on_signup on auth.users;
create trigger bind_people_on_signup after insert on auth.users for each row execute function app.bind_auth_user();

-- ================================================================ resident home
create or replace function public.resident_home(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql stable security invoker set search_path = '' as $$
declare r uuid := coalesce((p->>'resident_id')::uuid, app.me()); ay uuid := app.current_ay(); today date := current_date;
begin
  if r is null or not (r = app.me() or app.can_oversee(r)) then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  return jsonb_build_object(
    'resident', (select jsonb_build_object('id', pe.id, 'full_name', pe.full_name, 'resident_code', rs.resident_code,
                   'year_level', app.resident_year_level(r), 'section', app.resident_section(r))
                 from app.people pe join app.residents rs on rs.person_id = pe.id where pe.id = r),
    'rotation', (select jsonb_build_object('id', ra.id, 'area', ar.name, 'code', ar.code, 'starts_on', ra.starts_on,
                   'ends_on', ra.ends_on, 'supervisor', (select full_name from app.people where id = ra.supervisor_id),
                   'contract_template', ar.contract_template)
                 from app.rotation_assignments ra join app.rotation_areas ar on ar.code = ra.area_code
                 where ra.id = app.rotation_on(r, today)),
    'items', coalesce((select jsonb_agg(x order by x->>'sort') from (
        select jsonb_build_object(
          'kind', 'assessment', 'id', a.id, 'request_code', a.request_code, 'template_code', a.template_code,
          'title', t.title, 'status', a.status, 'next_actor', app.next_actor(a), 'row_version', a.row_version,
          'evaluator', (select full_name from app.people where id = a.evaluator_id),
          'due_on', a.due_on, 'updated_at', a.updated_at,
          'action', case a.status when 'returned' then 'Correct and resend' when 'released' then 'Acknowledge feedback'
                                  when 'declined' then 'Choose another evaluator' when 'expired' then 'Ask again' end,
          'reason', coalesce(a.return_reason, a.decline_reason),
          'sort', case a.status when 'returned' then '1' when 'released' then '2' when 'declined' then '3' else '6' end
                  || coalesce(a.due_on::text, '9999'))
        as x
        from app.assessments a join app.templates t on t.code = a.template_code
        where a.resident_id = r and (a.status in ('requested', 'accepted', 'in_progress', 'draft', 'returned', 'released', 'signed')
                                     or (a.status in ('declined', 'expired') and a.updated_at > now() - interval '30 days'
                                         and not exists (select 1 from app.assessments b where b.requirement_id = a.requirement_id
                                                         and b.id <> a.id and b.created_at > a.created_at)))
          and (a.status <> 'draft' or a.started_by = 'resident')
        union all
        select jsonb_build_object(
          'kind', 'requirement', 'id', q.id, 'title', rr.label, 'template_code', rr.template_code, 'month_no', q.month_no,
          'due_on', q.due_on, 'overdue', q.due_on < today, 'rule_status', rr.status,
          'action', case when rr.activity in ('minicex', 'cbd', 'omt', 'dops') then 'Request evaluation'
                         when rr.activity in ('reflection', 'self_assessment') then 'Write it' else null end,
          'next_actor', case when rr.activity in ('minicex', 'cbd', 'omt', 'dops', 'reflection', 'self_assessment')
                             then 'resident' else 'department' end,
          'activity', rr.activity,
          'sort', case when q.due_on < today then '0' else '4' end || q.due_on::text)
        from app.requirements q join app.requirement_rules rr on rr.id = q.rule_id
        left join app.templates t on t.code = rr.template_code
        where q.resident_id = r and q.status = 'open' and q.period_start <= today + 7
          and not exists (select 1 from app.assessments a where a.requirement_id = q.id
                          and a.status in ('requested', 'accepted', 'in_progress', 'draft', 'returned', 'signed', 'released'))
          and not exists (select 1 from app.resident_submissions s where s.requirement_id = q.id and s.status in ('submitted', 'reviewed'))
      ) y), '[]'::jsonb),
    'reassessments', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'request_code', a.request_code,
                       'title', t.title, 'signed_at', a.signed_at))
                     from app.assessments a join app.templates t on t.code = a.template_code
                     where a.resident_id = r and (a.outcome = 'below_mpl' or (a.template_code = 'F07-DOPS' and a.outcome = 'incomplete'))
                       and a.released_at is not null
                       and not exists (select 1 from app.assessments b where b.resident_id = r and b.template_code = a.template_code
                                       and b.signed_at > a.signed_at and b.outcome = 'meets_mpl'
                                       and b.skill_key is not distinct from a.skill_key)), '[]'::jsonb),
    'progress', public.progress_summary(jsonb_build_object('resident_id', r)),
    'released', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'request_code', a.request_code, 'title', t.title,
                     'released_at', a.released_at, 'acknowledged', a.acknowledged_at is not null) order by a.released_at desc)
                  from (select * from app.assessments where resident_id = r and released_at is not null
                        order by released_at desc limit 10) a join app.templates t on t.code = a.template_code), '[]'::jsonb),
    'unread', (select count(*) from app.notifications where person_id = app.me() and read_at is null));
end $$;

-- Completed / applicable with visible denominators, due-to-date and full year, exemptions excluded.
create or replace function public.progress_summary(p jsonb) returns jsonb
language sql stable security invoker set search_path = '' as $$
  with q as (
    select q.*, rr.code as rule_code, rr.label, rr.status as rule_status
    from app.requirements q join app.requirement_rules rr on rr.id = q.rule_id
    where q.resident_id = (p->>'resident_id')::uuid
      and q.academic_year_id = coalesce((p->>'academic_year_id')::uuid, app.current_ay())
      and q.status <> 'cancelled')
  select jsonb_build_object(
    'by_rule', coalesce((select jsonb_agg(jsonb_build_object('rule', rule_code, 'label', label, 'rule_status', rule_status,
        'done', done, 'due_to_date', due_to_date, 'full_year', full_year, 'exempt', exempt) order by rule_code)
      from (select rule_code, label, rule_status,
                   count(*) filter (where status = 'completed') done,
                   count(*) filter (where status <> 'exempt' and due_on <= current_date) due_to_date,
                   count(*) filter (where status <> 'exempt') full_year,
                   count(*) filter (where status = 'exempt') exempt
            from q group by rule_code, label, rule_status) s), '[]'::jsonb),
    'by_month', coalesce((select jsonb_agg(jsonb_build_object('month_no', month_no, 'done', done, 'applicable', applicable)
                                           order by month_no)
      from (select month_no, count(*) filter (where status = 'completed') done, count(*) filter (where status <> 'exempt') applicable
            from q group by month_no) m), '[]'::jsonb),
    'totals', (select jsonb_build_object(
        'done', count(*) filter (where status = 'completed'),
        'due_to_date', count(*) filter (where status <> 'exempt' and due_on <= current_date),
        'done_due_to_date', count(*) filter (where status = 'completed' and due_on <= current_date),
        'full_year', count(*) filter (where status <> 'exempt'),
        'exempt', count(*) filter (where status = 'exempt')) from q))
$$;

-- ================================================================ evaluator queue
create or replace function public.evaluator_queue(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql stable security invoker set search_path = '' as $$
declare me uuid := app.require_me();
begin
  return jsonb_build_object(
    'pending', app.queue_rows(me, array['requested']::app.assessment_status[]),
    'upcoming', app.queue_rows(me, array['accepted']::app.assessment_status[]),
    'drafts', app.queue_rows(me, array['draft', 'in_progress']::app.assessment_status[]),
    'awaiting_signature', app.queue_rows(me, array['signed']::app.assessment_status[]),
    'completed', coalesce((select jsonb_agg(row order by row->>'signed_at' desc) from (
        select jsonb_build_object('id', a.id, 'request_code', a.request_code, 'title', t.title, 'status', a.status,
          'resident', pe.full_name, 'year_level', a.year_level, 'signed_at', a.signed_at) row
        from app.assessments a join app.templates t on t.code = a.template_code join app.people pe on pe.id = a.resident_id
        where a.evaluator_id = me and a.status in ('released', 'acknowledged') and a.signed_at > now() - interval '60 days'
        limit 30) z), '[]'::jsonb),
    'assigned_residents', coalesce((select jsonb_agg(jsonb_build_object('id', pe.id, 'full_name', pe.full_name,
          'year_level', app.resident_year_level(pe.id),
          'rotation', (select ar.name from app.rotation_assignments ra join app.rotation_areas ar on ar.code = ra.area_code
                       where ra.id = app.rotation_on(pe.id, current_date))) order by pe.full_name)
        from app.residents rs join app.people pe on pe.id = rs.person_id
        where pe.active and app.person_can_evaluate(me, rs.person_id, current_date)), '[]'::jsonb));
end $$;

create or replace function app.queue_rows(p_me uuid, p_status app.assessment_status[]) returns jsonb
language sql stable security invoker set search_path = '' as $$
  select coalesce(jsonb_agg(row order by (row->>'urgency')::int, row->>'due_on', row->>'created_at'), '[]'::jsonb) from (
    select jsonb_build_object('id', a.id, 'request_code', a.request_code, 'template_code', a.template_code, 'title', t.title,
      'status', a.status, 'resident', pe.full_name, 'year_level', a.year_level,
      'rotation', (select ar.name from app.rotation_assignments ra join app.rotation_areas ar on ar.code = ra.area_code where ra.id = a.rotation_id),
      'encounter_ref', a.encounter_ref, 'encounter_date', a.encounter_date, 'due_on', a.due_on, 'created_at', a.created_at,
      'age_days', (current_date - (a.created_at at time zone 'Asia/Manila')::date), 'row_version', a.row_version,
      'urgency', case when a.due_on < current_date then 0 when a.due_on <= current_date + 2 then 1 else 2 end) row
    from app.assessments a join app.templates t on t.code = a.template_code join app.people pe on pe.id = a.resident_id
    where a.evaluator_id = p_me and a.status = any (p_status)) z
$$;

-- ================================================================ Training Officer / Training Core
create or replace function public.officer_grid(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql stable security invoker set search_path = '' as $$
declare me uuid := app.require_me(); ay uuid := coalesce((p->>'academic_year_id')::uuid, app.current_ay());
        mentees_only boolean := not app.is_officer();
begin
  if not (app.is_officer() or app.has_role('training_core')) then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  return jsonb_build_object(
    'academic_year', (select jsonb_build_object('id', id, 'label', label, 'starts_on', starts_on, 'ends_on', ends_on)
                      from app.academic_years where id = ay),
    'scope', case when mentees_only then 'mentees' else 'department' end,
    'rules', coalesce((select jsonb_agg(jsonb_build_object('code', rr.code, 'label', rr.label, 'status', rr.status) order by rr.code)
                       from app.requirement_rules rr join app.rulesets rs on rs.id = rr.ruleset_id
                       where rs.status in ('active', 'draft')
                         and exists (select 1 from app.requirements q where q.rule_id = rr.id and q.academic_year_id = ay)), '[]'::jsonb),
    'residents', coalesce((select jsonb_agg(res order by res->>'name') from (
      select jsonb_build_object('id', pe.id, 'name', pe.full_name, 'year_level', y.year_level, 'section', y.section,
        'cells', coalesce((select jsonb_object_agg(code, cell) from (
            select rr.code, jsonb_build_object(
              'done', count(*) filter (where q.status = 'completed'),
              'done_due', count(*) filter (where q.status = 'completed' and q.due_on <= current_date),
              'due', count(*) filter (where q.status <> 'exempt' and q.due_on <= current_date),
              'year', count(*) filter (where q.status <> 'exempt'),
              'overdue', count(*) filter (where q.status = 'open' and q.due_on < current_date),
              'exempt', count(*) filter (where q.status = 'exempt')) cell
            from app.requirements q join app.requirement_rules rr on rr.id = q.rule_id
            where q.resident_id = pe.id and q.academic_year_id = ay
              and (p->>'month_no' is null or q.month_no = (p->>'month_no')::int)
            group by rr.code) c), '{}'::jsonb),
        'below_mpl', (select count(*) from app.assessments a where a.resident_id = pe.id and a.outcome = 'below_mpl'
                        and a.released_at is not null),
        'rotation', (select ar.name from app.rotation_assignments ra join app.rotation_areas ar on ar.code = ra.area_code
                     where ra.id = app.rotation_on(pe.id, current_date))) res
      from app.resident_year_levels y join app.people pe on pe.id = y.resident_id
      where y.academic_year_id = ay and pe.active
        and (p->>'year_level' is null or y.year_level = (p->>'year_level')::int)
        and (p->>'section' is null or y.section = p->>'section')
        and (p->>'area_code' is null or exists (select 1 from app.rotation_assignments ra where ra.resident_id = pe.id
             and ra.area_code = p->>'area_code' and ra.status = 'active' and current_date between ra.starts_on and ra.ends_on))
        and app.can_oversee(pe.id)) z), '[]'::jsonb),
    'workload', coalesce((select jsonb_agg(w order by (w->>'pending')::int desc) from (
        select jsonb_build_object('evaluator', pe.full_name, 'evaluator_id', pe.id,
          'pending', count(*) filter (where a.status = 'requested'),
          'in_progress', count(*) filter (where a.status in ('accepted', 'in_progress', 'draft')),
          'overdue', count(*) filter (where a.status in ('requested', 'accepted', 'in_progress') and a.due_on < current_date),
          'oldest_days', max(current_date - (a.created_at at time zone 'Asia/Manila')::date)) w
        from app.assessments a join app.people pe on pe.id = a.evaluator_id
        where a.status in ('requested', 'accepted', 'in_progress', 'draft')
          and (p->>'evaluator_id' is null or a.evaluator_id = (p->>'evaluator_id')::uuid)
        group by pe.id, pe.full_name) z), '[]'::jsonb),
    'unassigned', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'request_code', a.request_code, 'status', a.status,
          'resident', (select full_name from app.people where id = a.resident_id), 'title', t.title, 'reason', a.decline_reason,
          'row_version', a.row_version) order by a.updated_at)
        from app.assessments a join app.templates t on t.code = a.template_code
        where a.status in ('declined', 'expired') and a.updated_at > now() - interval '60 days'
          and not exists (select 1 from app.assessments b where b.requirement_id = a.requirement_id and b.id <> a.id
                          and b.created_at > a.created_at)), '[]'::jsonb),
    'delays', jsonb_build_object(
      'evaluator', (select count(*) from app.assessments a where a.status in ('requested', 'accepted', 'in_progress', 'signed')
                    and a.due_on < current_date),
      'resident', (select count(*) from app.requirements q where q.status = 'open' and q.due_on < current_date
                   and q.academic_year_id = ay
                   and not exists (select 1 from app.assessments a where a.requirement_id = q.id
                                   and a.status not in ('declined', 'expired', 'cancelled')))
                  + (select count(*) from app.assessments a where a.status in ('returned', 'released')
                     and a.updated_at < now() - interval '7 days')),
    'overdue_signatures', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'request_code', a.request_code,
          'evaluator', (select full_name from app.people where id = a.evaluator_id),
          'resident', (select full_name from app.people where id = a.resident_id), 'due_on', a.due_on, 'status', a.status)
          order by a.due_on)
        from app.assessments a where a.status in ('accepted', 'in_progress', 'signed') and a.due_on < current_date), '[]'::jsonb));
end $$;

-- Drill-down from a grid cell to the named tasks behind it.
create or replace function public.officer_cell(p jsonb) returns jsonb
language sql stable security invoker set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'requirement_id', q.id, 'month_no', q.month_no, 'slot', q.slot, 'due_on', q.due_on, 'status', q.status,
      'exemption_reason', q.exemption_reason,
      'attempts', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'request_code', a.request_code, 'status', a.status,
                               'evaluator', (select full_name from app.people where id = a.evaluator_id),
                               'outcome', a.outcome, 'credited', a.credited, 'signed_at', a.signed_at) order by a.created_at)
                            from app.assessments a where a.requirement_id = q.id), '[]'::jsonb))
      order by q.month_no, q.slot), '[]'::jsonb)
  from app.requirements q join app.requirement_rules rr on rr.id = q.rule_id
  where q.resident_id = (p->>'resident_id')::uuid and rr.code = p->>'rule_code'
    and q.academic_year_id = coalesce((p->>'academic_year_id')::uuid, app.current_ay())
$$;

-- ================================================================ requirement generation
create or replace function public.generate_requirements(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); rs uuid := (p->>'ruleset_id')::uuid; ay app.academic_years;
        preview boolean := coalesce((p->>'preview')::boolean, true); created int := 0; planned int;
begin
  if not app.has_role('training_officer') then raise exception 'Only the Training Officer can apply requirements' using errcode = 'PT403'; end if;
  select * into ay from app.academic_years where id = (p->>'academic_year_id')::uuid;
  if not found then raise exception 'Academic year not found' using errcode = 'PT404'; end if;
  create temp table if not exists _plan (resident_id uuid, rule_id uuid, month_no int, slot int) on commit drop;
  truncate _plan;
  insert into _plan
  select y.resident_id, rr.id, m, s
  from app.resident_year_levels y
  join app.requirement_rules rr on rr.ruleset_id = rs and y.year_level = any (rr.year_levels)
  cross join lateral unnest(rr.months) m
  cross join lateral generate_series(1, rr.per_month) s
  where y.academic_year_id = ay.id
    and (p->>'resident_id' is null or y.resident_id = (p->>'resident_id')::uuid)
    and not exists (select 1 from app.requirements q where q.resident_id = y.resident_id and q.rule_id = rr.id
                    and q.academic_year_id = ay.id and q.month_no = m and q.slot = s);
  select count(*) into planned from _plan;
  if not preview then
    insert into app.requirements (resident_id, rule_id, academic_year_id, month_no, slot, period_start, period_end, due_on)
    select resident_id, rule_id, ay.id, month_no, slot,
           (ay.starts_on + make_interval(months => month_no - 1))::date,
           (ay.starts_on + make_interval(months => month_no) - interval '1 day')::date,
           (ay.starts_on + make_interval(months => month_no) - interval '1 day')::date
    from _plan;
    get diagnostics created = row_count;
    perform app.log('generate_requirements', 'ruleset', rs::text, jsonb_build_object('created', created, 'academic_year', ay.label));
  end if;
  return jsonb_build_object('preview', preview, 'to_create', planned, 'created', created,
    'by_rule', (select coalesce(jsonb_object_agg(code, n), '{}'::jsonb) from (
       select rr.code, count(*) n from _plan pl join app.requirement_rules rr on rr.id = pl.rule_id group by rr.code) x));
end $$;

create or replace function public.exempt_requirement(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); q app.requirements;
begin
  select * into q from app.requirements where id = (p->>'id')::uuid for update;
  if not found then raise exception 'Requirement not found' using errcode = 'PT404'; end if;
  if not app.person_is_officer_for(me, q.resident_id) then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  if length(trim(coalesce(p->>'reason', ''))) < 5 then raise exception 'Document the reason for the exemption' using errcode = '22023'; end if;
  if q.status <> 'open' then raise exception 'Only open requirements can be exempted' using errcode = 'PT409'; end if;
  update app.requirements set status = 'exempt', exemption_reason = p->>'reason', exempted_by = me where id = q.id;
  perform app.log('exempt', 'requirement', q.id::text, jsonb_build_object('reason', p->>'reason'));
  return jsonb_build_object('ok', true);
end $$;

-- ================================================================ administration
create or replace function public.admin_upsert_person(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); pid uuid;
begin
  if not (app.has_role('account_admin') or app.has_role('training_officer')) then
    raise exception 'Not allowed' using errcode = 'PT403';
  end if;
  if coalesce(p->>'email', '') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Valid email required' using errcode = '22023'; end if;
  insert into app.people (email, full_name, display_title, invited_at)
  values (lower(p->>'email'), p->>'full_name', nullif(p->>'display_title', ''), now())
  on conflict (lower(email)) do update set full_name = excluded.full_name, display_title = excluded.display_title
  returning id into pid;
  perform app.log('upsert_person', 'person', pid::text);
  return jsonb_build_object('id', pid);
end $$;

create or replace function public.admin_grant_role(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); target uuid := (p->>'person_id')::uuid; r app.app_role := (p->>'role')::app.app_role; rid uuid;
begin
  if target = me then raise exception 'Nobody can grant themselves a role' using errcode = 'PT403'; end if;
  if not (app.has_role('account_admin')
          or (app.has_role('training_officer') and r not in ('account_admin', 'training_officer'))) then
    raise exception 'Not allowed to grant %', r using errcode = 'PT403';
  end if;
  insert into app.role_assignments (person_id, role, section, starts_on, ends_on, granted_by, reason)
  values (target, r, nullif(p->>'section', ''), coalesce((p->>'starts_on')::date, current_date), (p->>'ends_on')::date, me,
          nullif(p->>'reason', ''))
  returning id into rid;
  perform app.log('grant_role', 'role_assignment', rid::text, jsonb_build_object('person', target, 'role', r));
  return jsonb_build_object('id', rid);
end $$;

create or replace function public.admin_revoke_role(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); ra app.role_assignments;
begin
  select * into ra from app.role_assignments where id = (p->>'id')::uuid for update;
  if not found then raise exception 'Not found' using errcode = 'PT404'; end if;
  if not (app.has_role('account_admin') or (app.has_role('training_officer') and ra.role not in ('account_admin', 'training_officer'))) then
    raise exception 'Not allowed' using errcode = 'PT403';
  end if;
  update app.role_assignments set revoked_at = now(), revoked_by = me, reason = coalesce(nullif(p->>'reason', ''), reason)
   where id = ra.id and revoked_at is null;
  perform app.log('revoke_role', 'role_assignment', ra.id::text);
  return jsonb_build_object('ok', true);
end $$;

-- Promotion adds a year-level row for the new academic year; earlier rows and records stay.
create or replace function public.admin_set_resident(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); pid uuid := (p->>'person_id')::uuid;
begin
  if not app.has_role('training_officer') then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  if not app.person_has_role(pid, 'resident') then raise exception 'Grant the resident role first' using errcode = 'PT409'; end if;
  insert into app.residents (person_id, resident_code, training_started_on)
  values (pid, p->>'resident_code', (p->>'training_started_on')::date)
  on conflict (person_id) do nothing;
  insert into app.resident_year_levels (resident_id, academic_year_id, year_level, section, recorded_by)
  values (pid, (p->>'academic_year_id')::uuid, (p->>'year_level')::smallint, nullif(p->>'section', ''), me)
  on conflict (resident_id, academic_year_id) do update set year_level = excluded.year_level, section = excluded.section,
     recorded_by = me, recorded_at = now();
  perform app.log('set_resident', 'resident', pid::text, p - 'person_id');
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_assign_rotation(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); rid uuid;
begin
  if not app.person_is_officer_for(me, (p->>'resident_id')::uuid) then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  if exists (select 1 from app.rotation_assignments where resident_id = (p->>'resident_id')::uuid and status = 'active'
             and daterange(starts_on, ends_on, '[]') && daterange((p->>'starts_on')::date, (p->>'ends_on')::date, '[]')) then
    raise exception 'This overlaps another active rotation for the resident' using errcode = 'PT409';
  end if;
  insert into app.rotation_assignments (resident_id, area_code, academic_year_id, starts_on, ends_on, supervisor_id, created_by)
  values ((p->>'resident_id')::uuid, p->>'area_code', coalesce((p->>'academic_year_id')::uuid, app.current_ay((p->>'starts_on')::date)),
          (p->>'starts_on')::date, (p->>'ends_on')::date, nullif(p->>'supervisor_id', '')::uuid, me)
  returning id into rid;
  perform app.log('assign_rotation', 'rotation', rid::text);
  return jsonb_build_object('id', rid);
end $$;

create or replace function public.admin_assign_supervision(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); sid uuid;
begin
  if not app.is_officer() then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  if p->>'resident_id' is not null and not app.person_is_officer_for(me, (p->>'resident_id')::uuid) then
    raise exception 'Not allowed for this resident' using errcode = 'PT403';
  end if;
  insert into app.supervision (supervisor_id, resident_id, area_code, relation, starts_on, ends_on, created_by)
  values ((p->>'supervisor_id')::uuid, nullif(p->>'resident_id', '')::uuid, nullif(p->>'area_code', ''), p->>'relation',
          (p->>'starts_on')::date, (p->>'ends_on')::date, me)
  returning id into sid;
  perform app.log('assign_supervision', 'supervision', sid::text);
  return jsonb_build_object('id', sid);
end $$;

-- Roster import: preview shows exactly what would change; apply does it in one transaction.
create or replace function public.import_roster(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); row jsonb; out jsonb := '[]'::jsonb; preview boolean := coalesce((p->>'preview')::boolean, true);
        pid uuid; problems text[]; n_ok int := 0; ay uuid := (p->>'academic_year_id')::uuid;
begin
  if not app.has_role('training_officer') then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  if ay is null or not exists (select 1 from app.academic_years where id = ay) then
    raise exception 'Choose the academic year' using errcode = '22023';
  end if;
  for row in select value from jsonb_array_elements(coalesce(p->'rows', '[]'::jsonb)) loop
    problems := '{}';
    if coalesce(row->>'email', '') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then problems := problems || 'invalid email'; end if;
    if length(trim(coalesce(row->>'full_name', ''))) < 2 then problems := problems || 'name missing'; end if;
    if coalesce(row->>'year_level', '') !~ '^[123]$' then problems := problems || 'year level must be 1, 2 or 3'; end if;
    if coalesce(row->>'resident_code', '') !~ '^[A-Za-z0-9-]{2,20}$' then problems := problems || 'resident code must be 2–20 letters/digits'; end if;
    select id into pid from app.people where lower(email) = lower(row->>'email');
    out := out || jsonb_build_object('email', row->>'email', 'full_name', row->>'full_name', 'year_level', row->>'year_level',
            'action', case when array_length(problems, 1) > 0 then 'skip' when pid is null then 'create' else 'update' end,
            'problems', to_jsonb(problems));
    if not preview and coalesce(array_length(problems, 1), 0) = 0 then
      insert into app.people (email, full_name, invited_at) values (lower(row->>'email'), row->>'full_name', now())
      on conflict (lower(email)) do update set full_name = excluded.full_name returning id into pid;
      if not app.person_has_role(pid, 'resident') then
        insert into app.role_assignments (person_id, role, granted_by, reason) values (pid, 'resident', me, 'roster import');
      end if;
      insert into app.residents (person_id, resident_code, training_started_on)
      values (pid, row->>'resident_code', coalesce((row->>'training_started_on')::date, current_date))
      on conflict (person_id) do nothing;
      insert into app.resident_year_levels (resident_id, academic_year_id, year_level, section, recorded_by)
      values (pid, ay, (row->>'year_level')::smallint, nullif(row->>'section', ''), me)
      on conflict (resident_id, academic_year_id) do update set year_level = excluded.year_level, section = excluded.section;
      n_ok := n_ok + 1;
    end if;
  end loop;
  if not preview then perform app.log('import_roster', 'roster', null, jsonb_build_object('applied', n_ok)); end if;
  return jsonb_build_object('preview', preview, 'rows', out, 'applied', n_ok);
end $$;

-- Directory for admin screens (email visible only to account admins and the Training Officer).
create or replace function public.admin_people(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not (app.has_role('account_admin') or app.has_role('training_officer')) then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', pe.id, 'full_name', pe.full_name, 'email', pe.email,
      'display_title', pe.display_title, 'active', pe.active, 'activated', pe.user_id is not null,
      'roles', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'role', r.role, 'section', r.section,
                         'starts_on', r.starts_on, 'ends_on', r.ends_on)) from app.role_assignments r
                         where r.person_id = pe.id and r.revoked_at is null), '[]'::jsonb),
      'resident', (select jsonb_build_object('code', rs.resident_code, 'year_level', app.resident_year_level(pe.id))
                   from app.residents rs where rs.person_id = pe.id)) order by pe.full_name)
    from app.people pe), '[]'::jsonb);
end $$;

create or replace function public.reference_data(p jsonb default '{}'::jsonb) returns jsonb
language sql stable security invoker set search_path = '' as $$
  select jsonb_build_object(
    'academic_years', (select coalesce(jsonb_agg(to_jsonb(y) order by y.starts_on), '[]') from app.academic_years y),
    'areas', (select coalesce(jsonb_agg(to_jsonb(a) order by a.name), '[]') from app.rotation_areas a),
    'templates', (select coalesce(jsonb_agg(jsonb_build_object('code', t.code, 'form_no', t.form_no, 'title', t.title, 'kind', t.kind,
                    'review_status', (select tv.review_status from app.template_versions tv where tv.template_code = t.code order by version desc limit 1),
                    'open_flags', (select count(*) from app.template_flags f join app.template_versions tv on tv.id = f.template_version_id
                                   where tv.template_code = t.code and f.status = 'open')) order by t.form_no, t.code), '[]')
                  from app.templates t),
    'settings', (select coalesce(jsonb_object_agg(key, jsonb_build_object('value', value, 'status', status, 'note', note)), '{}')
                 from app.settings))
$$;
