-- Remaining modules: DOPS teaching and credit, CbD case selection, resident-authored submissions (Forms 9 and 11),
-- multi-source feedback (Forms 8 and 18), learning contracts (Form 13), exam results.

-- ================================================================ DOPS
create or replace function public.record_dops_teaching(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); r uuid := (p->>'resident_id')::uuid; d date := coalesce((p->>'done_on')::date, current_date);
        v_step int := (p->>'step')::int; skill text := p->>'skill_key';
begin
  if not app.person_can_evaluate(me, r, d) then raise exception 'You are not assigned to this resident' using errcode = 'PT403'; end if;
  if not exists (select 1 from app.template_versions tv, jsonb_array_elements(tv.definition->'skills') k
                 where tv.template_code = 'F07-DOPS' and k.value->>'key' = skill) then
    raise exception 'Unknown procedure' using errcode = '22023';
  end if;
  if v_step is null or v_step not between 1 and 4 then raise exception 'Step must be 1 to 4' using errcode = '22023'; end if;
  insert into app.dops_teaching (resident_id, skill_key, step, teacher_id, done_on) values (r, skill, v_step, me, d)
  on conflict (resident_id, skill_key, step) do nothing;
  perform app.log('dops_teaching', 'resident', r::text, jsonb_build_object('skill', skill, 'step', v_step));
  return jsonb_build_object('ok', true, 'steps_done', (select count(*) from app.dops_teaching where resident_id = r and skill_key = skill));
end $$;

-- Credit rules, now including DOPS (one qualifying summative per skill; mandatory skills must be unassisted).
create or replace function app.apply_credit(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare a app.assessments; cond text; ready boolean; comp jsonb; resp jsonb; qualifies boolean; rule jsonb;
begin
  select * into a from app.assessments where id = p_id;
  select completion_condition into cond from app.templates where code = a.template_code;
  ready := case cond when 'signed' then a.status in ('signed', 'released', 'acknowledged')
                     when 'released' then a.status in ('released', 'acknowledged')
                     else a.status = 'acknowledged' end;
  if not ready then return; end if;
  select computed, responses into comp, resp from app.assessment_versions where assessment_id = a.id and version = a.signed_version;
  if a.template_code = 'F07-DOPS' then
    rule := app.setting('dops_qualifying_rule');
    qualifies := a.evaluation_type = 'summative'
      and not coalesce((comp->>'step_missed')::boolean, true)
      and coalesce((comp->>'lowest_step')::int, 0) >= coalesce((app.setting('mpl')->>'value')::int, 7)
      and (comp->>'category' = 'desirable' or not coalesce((rule->>'mandatory_requires_without_assist')::boolean, true)
           or resp->>'assistance' = 'without_assist')
      and not exists (select 1 from app.assessments b where b.resident_id = a.resident_id and b.template_code = 'F07-DOPS'
                      and b.skill_key = a.skill_key and b.credited and b.id <> a.id);
  elsif a.template_code = 'F05-MINICEX' and coalesce((app.setting('minicex_credit')->>'requires_all_domains')::boolean, true) then
    qualifies := coalesce((comp->>'all_sections_complete')::boolean, false);
  else
    qualifies := comp->>'outcome' is distinct from 'incomplete';
  end if;
  if not qualifies then return; end if;
  update app.assessments set credited = true where id = a.id and not credited;
  if a.requirement_id is not null then
    update app.requirements set status = 'completed', completed_by = a.id, completed_at = now()
     where id = a.requirement_id and status = 'open';
  end if;
end $$;

create or replace function public.dops_history(p jsonb) returns jsonb
language plpgsql stable security invoker set search_path = '' as $$
declare r uuid := coalesce((p->>'resident_id')::uuid, app.me()); def jsonb;
begin
  if not (r = app.me() or app.can_oversee(r) or app.person_can_evaluate(app.me(), r)) then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  select definition into def from app.template_versions where template_code = 'F07-DOPS' order by version desc limit 1;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'skill', k.value->>'key', 'name', k.value->>'skill_name', 'category', k.value->>'category',
      'teaching_steps', coalesce((select jsonb_agg(jsonb_build_object('step', t.step, 'done_on', t.done_on,
                          'teacher', (select full_name from app.people where id = t.teacher_id)) order by t.step)
                        from app.dops_teaching t where t.resident_id = r and t.skill_key = k.value->>'key'), '[]'::jsonb),
      'attempts', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'request_code', a.request_code, 'type', a.evaluation_type,
                          'status', a.status, 'signed_at', a.signed_at, 'credited', a.credited,
                          'outcome', case when a.released_at is not null or a.evaluator_id = app.me() or app.can_oversee(r) then a.outcome end,
                          'lowest_step', v.computed->'lowest_step', 'step_missed', v.computed->'step_missed', 'assistance', v.responses->'assistance')
                          order by a.created_at)
                    from app.assessments a left join app.assessment_versions v on v.assessment_id = a.id and v.version = a.signed_version
                    where a.resident_id = r and a.template_code = 'F07-DOPS' and a.skill_key = k.value->>'key'), '[]'::jsonb))
      order by k.ordinality)
    from jsonb_array_elements(def->'skills') with ordinality k), '[]'::jsonb);
end $$;

-- ================================================================ CbD: resident proposes cases, evaluator selects one

create or replace function public.propose_cases(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); a app.assessments; codes text[];
begin
  a := app.lock_assessment((p->>'id')::uuid, (p->>'row_version')::int);
  if a.resident_id <> me then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  if a.template_code <> 'F06-CBD' or a.status not in ('requested', 'returned', 'accepted') then
    raise exception 'Cases can be proposed only on an open CbD request' using errcode = 'PT409';
  end if;
  select array_agg(distinct trim(x)) into codes from jsonb_array_elements_text(p->'cases') x where trim(x) <> '';
  if coalesce(cardinality(codes), 0) < 1 then raise exception 'Propose at least one case code' using errcode = '22023'; end if;
  if exists (select 1 from unnest(codes) c where c !~ '^[A-Za-z0-9][A-Za-z0-9._-]{1,39}$') then
    raise exception 'Case codes: 2–40 letters, digits, dot, dash or underscore' using errcode = '22023';
  end if;
  update app.assessments set proposed_cases = codes, row_version = row_version + 1, updated_at = now() where id = a.id;
  return jsonb_build_object('ok', true, 'row_version', a.row_version + 1);
end $$;

create or replace function public.select_case(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); a app.assessments;
begin
  a := app.lock_assessment((p->>'id')::uuid, (p->>'row_version')::int);
  if a.evaluator_id <> me then raise exception 'Only the evaluator selects the case' using errcode = 'PT403'; end if;
  if a.status not in ('accepted', 'in_progress', 'draft') then raise exception 'Not editable now' using errcode = 'PT409'; end if;
  if not (p->>'case' = any (coalesce(a.proposed_cases, '{}'))) then raise exception 'Choose one of the proposed cases' using errcode = '22023'; end if;
  update app.assessments set encounter_ref = p->>'case', row_version = row_version + 1, updated_at = now() where id = a.id;
  perform app.event(a.id, 'case_selected', a.status, a.status, p->>'case');
  return jsonb_build_object('ok', true, 'row_version', a.row_version + 1);
end $$;

-- ================================================================ resident-authored: self-assessment (Form 9) and reflection (Form 11)
create or replace function app.validate_submission(p_code text, p_content jsonb) returns void
language plpgsql stable security definer set search_path = '' as $$
declare def jsonb; k text;
begin
  select definition into def from app.template_versions where template_code = p_code order by version desc limit 1;
  if p_code = 'F11-REFLECT' then
    for k in select jsonb_object_keys(p_content) loop
      if k not in ('title', 'paper', 'linked_activity') then raise exception 'unknown field %', k using errcode = '22023'; end if;
    end loop;
    if length(coalesce(p_content->>'paper', '')) > 20000 then raise exception 'Reflection is too long' using errcode = '22023'; end if;
  elsif p_code = 'F09-SELF' then
    perform app.validate_responses(def, p_content);
    if exists (select 1 from jsonb_object_keys(coalesce(p_content->'text', '{}'::jsonb)) k2 where k2 = 'tcf_feedback') then
      raise exception 'The training core feedback is written by the reviewer' using errcode = '22023';
    end if;
  else
    raise exception 'Not a resident-authored form' using errcode = '22023';
  end if;
end $$;

create or replace function public.save_submission(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); s app.resident_submissions; v_code text := p->>'template_code'; v_content jsonb := coalesce(p->'content', '{}'::jsonb);
begin
  if p->>'id' is null then
    select * into s from app.resident_submissions where client_token = (p->>'client_token')::uuid;
    if found then
      if s.resident_id <> me then raise exception 'Not allowed' using errcode = 'PT403'; end if;
      return jsonb_build_object('id', s.id, 'row_version', s.row_version, 'duplicate', true);
    end if;
    if not exists (select 1 from app.residents where person_id = me) then raise exception 'Only residents write these' using errcode = 'PT403'; end if;
    perform app.validate_submission(v_code, v_content);
    insert into app.resident_submissions (template_code, template_version_id, resident_id, requirement_id, rotation_id, title, trigger,
      content, client_token)
    values (v_code, app.usable_version(v_code), me, nullif(p->>'requirement_id', '')::uuid, app.rotation_on(me, current_date),
            nullif(p->>'title', ''), coalesce(p->>'trigger', case when p->>'requirement_id' is null then 'event' else 'scheduled' end),
            v_content, (p->>'client_token')::uuid)
    returning * into s;
    if s.requirement_id is not null and not exists (select 1 from app.requirements q join app.requirement_rules rr on rr.id = q.rule_id
        where q.id = s.requirement_id and q.resident_id = me and rr.template_code = v_code) then
      raise exception 'Requirement does not match this form' using errcode = '22023';
    end if;
    return jsonb_build_object('id', s.id, 'row_version', s.row_version, 'saved_at', s.updated_at);
  end if;
  select * into s from app.resident_submissions where id = (p->>'id')::uuid for update;
  if not found or s.resident_id <> me then raise exception 'Not found' using errcode = 'PT404'; end if;
  if s.row_version <> (p->>'row_version')::int then raise exception 'Changed on another device — reload to continue' using errcode = 'PT409'; end if;
  if s.status not in ('draft', 'returned') then raise exception 'Already submitted' using errcode = 'PT409'; end if;
  perform app.validate_submission(s.template_code, v_content);
  update app.resident_submissions set content = v_content, title = coalesce(nullif(p->>'title', ''), title),
         row_version = row_version + 1, updated_at = now() where id = s.id returning * into s;
  return jsonb_build_object('id', s.id, 'row_version', s.row_version, 'saved_at', s.updated_at);
end $$;

create or replace function public.submit_submission(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); s app.resident_submissions; rv uuid := (p->>'reviewer_id')::uuid; def jsonb; n_items int; n_scored int;
begin
  select * into s from app.resident_submissions where id = (p->>'id')::uuid for update;
  if not found or s.resident_id <> me then raise exception 'Not found' using errcode = 'PT404'; end if;
  if s.row_version <> (p->>'row_version')::int then raise exception 'Changed on another device — reload to continue' using errcode = 'PT409'; end if;
  if s.status not in ('draft', 'returned') then raise exception 'Already submitted' using errcode = 'PT409'; end if;
  if s.template_code = 'F11-REFLECT' and length(trim(coalesce(s.content->>'paper', ''))) < 50 then
    raise exception 'Write the reflection before submitting' using errcode = '22023';
  end if;
  if s.template_code = 'F09-SELF' then
    select definition into def from app.template_versions where id = s.template_version_id;
    select count(*), count(*) filter (where s.content->'scores' ? i.key) into n_items, n_scored from app.score_items(def) i;
    if n_scored < n_items then raise exception 'Answer all % items (% answered)', n_items, n_scored using errcode = '22023'; end if;
  end if;
  if rv = me or not (app.person_can_evaluate(rv, me) and (s.template_code <> 'F09-SELF'
       or app.person_has_role(rv, 'training_core') or app.person_has_role(rv, 'training_officer'))) then
    raise exception 'Choose an assigned reviewer (Form 9 needs Training Core Faculty)' using errcode = 'PT403';
  end if;
  update app.resident_submissions set status = 'submitted', submitted_at = now(), reviewer_id = rv, row_version = row_version + 1,
         updated_at = now() where id = s.id;
  perform app.notify(rv, 'review', 'A resident submission is waiting for your review', '#/review/' || s.id);
  return jsonb_build_object('ok', true, 'row_version', s.row_version + 1);
end $$;

create or replace function public.review_submission(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); s app.resident_submissions; def jsonb; rev jsonb := coalesce(p->'review', '{}'::jsonb); dec text := p->>'decision';
begin
  select * into s from app.resident_submissions where id = (p->>'id')::uuid for update;
  if not found or s.reviewer_id is distinct from me then raise exception 'Not your review' using errcode = 'PT403'; end if;
  if s.row_version <> (p->>'row_version')::int then raise exception 'Changed elsewhere — reload' using errcode = 'PT409'; end if;
  if s.status <> 'submitted' then raise exception 'Nothing to review' using errcode = 'PT409'; end if;
  if dec = 'return' then
    if length(trim(coalesce(p->>'reason', ''))) < 3 then raise exception 'Say what to revise' using errcode = '22023'; end if;
    update app.resident_submissions set status = 'returned', review = jsonb_build_object('returned_reason', p->>'reason'),
           row_version = row_version + 1, updated_at = now() where id = s.id;
    perform app.notify(s.resident_id, 'returned', 'Your submission was returned for revision', '#/r/log');
    return jsonb_build_object('ok', true);
  end if;
  if coalesce((p->>'attest')::boolean, false) is not true then raise exception 'Confirm the attestation' using errcode = '22023'; end if;
  select definition into def from app.template_versions where id = s.template_version_id;
  if s.template_code = 'F11-REFLECT' then
    perform app.validate_responses(def, rev);
    if (select count(*) from jsonb_object_keys(coalesce(rev->'choices', '{}'::jsonb))) < 5 then
      raise exception 'Mark all five components' using errcode = '22023';
    end if;
  else
    if exists (select 1 from jsonb_object_keys(rev) k where k <> 'text')
       or exists (select 1 from jsonb_object_keys(coalesce(rev->'text', '{}'::jsonb)) k where k <> 'tcf_feedback') then
      raise exception 'Only the training core feedback is written by the reviewer' using errcode = '22023';
    end if;
  end if;
  update app.resident_submissions set status = 'reviewed', review = rev, reviewed_at = now(), row_version = row_version + 1,
         updated_at = now() where id = s.id;
  if s.requirement_id is not null then
    update app.requirements set status = 'completed', completed_at = now() where id = s.requirement_id and status = 'open';
  end if;
  perform app.notify(s.resident_id, 'reviewed', 'Feedback on your submission is ready', '#/r/log');
  perform app.log('review_submission', 'submission', s.id::text);
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.acknowledge_submission(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me();
begin
  update app.resident_submissions set acknowledged_at = now(), row_version = row_version + 1
   where id = (p->>'id')::uuid and resident_id = me and status = 'reviewed' and acknowledged_at is null;
  if not found then raise exception 'Nothing to acknowledge' using errcode = 'PT409'; end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.list_submissions(p jsonb default '{}'::jsonb) returns jsonb
language sql stable security invoker set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'template_code', s.template_code, 'title', coalesce(s.title, t.title),
      'status', s.status, 'trigger', s.trigger, 'row_version', s.row_version, 'content', s.content,
      'review', case when s.status in ('reviewed', 'returned') or s.reviewer_id = app.me() then s.review end,
      'resident', (select full_name from app.people where id = s.resident_id), 'mine', s.resident_id = app.me(),
      'year_level', app.resident_year_level(s.resident_id, coalesce((s.submitted_at at time zone 'Asia/Manila')::date, current_date)),
      'reviewer', (select full_name from app.people where id = s.reviewer_id), 'is_reviewer', s.reviewer_id = app.me(),
      'requirement_id', s.requirement_id, 'submitted_at', s.submitted_at, 'reviewed_at', s.reviewed_at,
      'acknowledged_at', s.acknowledged_at, 'updated_at', s.updated_at) order by s.updated_at desc), '[]'::jsonb)
  from app.resident_submissions s join app.templates t on t.code = s.template_code
  where (p->>'role' is null or (p->>'role' = 'reviewer' and s.reviewer_id = app.me() and s.status = 'submitted')
         or (p->>'role' = 'mine' and s.resident_id = app.me()))
$$;

-- ================================================================ MSF (Forms 8 and 18)
alter table app.msf_campaigns add column if not exists released_comments jsonb not null default '[]'::jsonb;
alter table app.msf_campaigns add constraint msf_creator_not_subject check (created_by <> subject_id);

create or replace function public.create_msf_campaign(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); v_code text := p->>'template_code'; subj uuid := (p->>'subject_id')::uuid; cap text := p->>'subject_capacity';
        cid uuid; minsize int := coalesce((p->>'min_group_size')::int, (app.setting('msf_policy')->>'min_group_size')::int, 3);
begin
  if v_code = 'F08-MSF-RES' then
    if not app.person_is_officer_for(me, subj) then raise exception 'Not allowed' using errcode = 'PT403'; end if;
    cap := 'resident';
  elsif v_code = 'F18-MSF-FAC' then
    if not (app.has_role('training_officer') or app.has_role('chair')) then raise exception 'Not allowed' using errcode = 'PT403'; end if;
    if cap not in ('training_core', 'chair', 'training_officer') or not app.person_has_role(subj, cap::app.app_role) then
      raise exception 'The subject does not hold that role' using errcode = '22023';
    end if;
  else raise exception 'Not an MSF form' using errcode = '22023'; end if;
  if subj = me then raise exception 'Nobody sets up feedback about themselves' using errcode = 'PT403'; end if;
  if (p->>'reviewer_id')::uuid = subj then raise exception 'The independent reviewer cannot be the subject' using errcode = '22023'; end if;
  insert into app.msf_campaigns (template_code, template_version_id, subject_id, subject_capacity, requirement_id, period_label, closes_on,
    min_group_size, reviewer_id, created_by)
  values (v_code, app.usable_version(v_code), subj, cap, nullif(p->>'requirement_id', '')::uuid, p->>'period_label', (p->>'closes_on')::date,
    minsize, (p->>'reviewer_id')::uuid, me)
  returning id into cid;
  perform app.log('create_msf', 'msf_campaign', cid::text);
  return jsonb_build_object('id', cid);
end $$;

create or replace function public.invite_msf(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); c app.msf_campaigns; r jsonb; n int := 0;
begin
  select * into c from app.msf_campaigns where id = (p->>'campaign_id')::uuid;
  if not found or c.created_by <> me then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  if c.status <> 'open' then raise exception 'Campaign is closed' using errcode = 'PT409'; end if;
  for r in select value from jsonb_array_elements(p->'respondents') loop
    if (r->>'person_id')::uuid = c.subject_id then raise exception 'The subject cannot answer about themselves' using errcode = '22023'; end if;
    insert into app.msf_invitations (campaign_id, respondent_id, respondent_group) values (c.id, (r->>'person_id')::uuid, r->>'group')
    on conflict do nothing;
    if found then n := n + 1; perform app.notify((r->>'person_id')::uuid, 'msf', 'A feedback survey is waiting for you', '#/survey'); end if;
  end loop;
  return jsonb_build_object('invited', n);
end $$;

-- Pending surveys for the signed-in respondent. Section E is offered only when the subject is the Chair or Training Officer.
create or replace function public.my_surveys(p jsonb default '{}'::jsonb) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('invitation_id', i.id, 'campaign_id', c.id, 'template_code', c.template_code,
      'subject', (select full_name from app.people where id = c.subject_id), 'subject_capacity', c.subject_capacity,
      'period_label', c.period_label, 'closes_on', c.closes_on,
      'definition', case when c.subject_capacity in ('chair', 'training_officer') then tv.definition
                         else jsonb_set(tv.definition, '{sections}', (select coalesce(jsonb_agg(s.value), '[]'::jsonb)
                              from jsonb_array_elements(tv.definition->'sections') s where not (s.value ? 'applies_to'))) end)
      order by c.closes_on), '[]'::jsonb)
  from app.msf_invitations i join app.msf_campaigns c on c.id = i.campaign_id join app.template_versions tv on tv.id = c.template_version_id
  where i.respondent_id = app.me() and i.status = 'pending' and c.status = 'open' and c.closes_on >= current_date
$$;

create or replace function public.submit_msf(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); i app.msf_invitations; c app.msf_campaigns; def jsonb; k text; v jsonb; it record;
        ans jsonb := coalesce(p->'answers', '{}'::jsonb); nar jsonb := coalesce(p->'narrative', '{}'::jsonb);
begin
  select * into i from app.msf_invitations where id = (p->>'invitation_id')::uuid for update;
  if not found or i.respondent_id <> me then raise exception 'Not found' using errcode = 'PT404'; end if;
  if i.status <> 'pending' then raise exception 'You already answered this survey' using errcode = 'PT409'; end if;
  select * into c from app.msf_campaigns where id = i.campaign_id;
  if c.status <> 'open' or c.closes_on < current_date then raise exception 'This survey is closed' using errcode = 'PT409'; end if;
  select definition into def from app.template_versions where id = c.template_version_id;
  for k, v in select * from jsonb_each(ans) loop
    select * into it from app.score_items(def) s where s.key = k;
    if not found then raise exception 'unknown item %', k using errcode = '22023'; end if;
    if it.section = 'E' and c.subject_capacity not in ('chair', 'training_officer') then
      raise exception 'Section E applies only to the Chair and Training Officer' using errcode = '22023';
    end if;
    if v #>> '{}' = 'NA' then
      if not it.na_allowed then raise exception 'N/A is not allowed for %', k using errcode = '22023'; end if;
    elsif jsonb_typeof(v) <> 'number' or (v #>> '{}')::numeric not in (1, 2, 3, 4, 5) then
      raise exception 'Answer for % must be 1–5%', k, case when it.na_allowed then ' or N/A' else '' end using errcode = '22023';
    end if;
  end loop;
  for k in select jsonb_object_keys(nar) loop
    if not exists (select 1 from jsonb_array_elements(def->'narrative') n where n.value->>'key' = k)
       and not (k like '%.feedback' and exists (select 1 from jsonb_array_elements(def->'sections') s where s.value->>'key' = split_part(k, '.', 1))) then
      raise exception 'unknown comment field %', k using errcode = '22023';
    end if;
  end loop;
  if c.template_code = 'F08-MSF-RES' and length(trim(coalesce(p->>'profession_position', ''))) = 0 then
    raise exception 'Profession/Position is required' using errcode = '22023';
  end if;
  insert into app.msf_responses (campaign_id, invitation_id, respondent_group, profession_position, answers, narrative)
  values (c.id, i.id, i.respondent_group, nullif(p->>'profession_position', ''), ans, nar);
  update app.msf_invitations set status = 'submitted' where id = i.id;
  return jsonb_build_object('ok', true);
end $$;

-- Report. Raw comments are visible only to the independent reviewer; the subject and officers see the released summary,
-- and only groups that reach the minimum size. Respondent identities are never part of any report.
create or replace function public.msf_report(p jsonb) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare me uuid := app.require_me(); c app.msf_campaigns; def jsonb; n int; is_reviewer boolean; can_summary boolean;
        v_answers jsonb[]; groups jsonb;
begin
  select * into c from app.msf_campaigns where id = (p->>'campaign_id')::uuid;
  if not found then raise exception 'Not found' using errcode = 'PT404'; end if;
  is_reviewer := c.reviewer_id = me and c.subject_id <> me;
  can_summary := c.status = 'released' and (c.subject_id = me
                   or (c.subject_capacity = 'resident' and app.person_is_officer_for(me, c.subject_id))
                   or (c.subject_capacity <> 'resident' and c.created_by = me));
  if not (is_reviewer or can_summary or c.created_by = me) then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  select definition into def from app.template_versions where id = c.template_version_id;
  select count(*), array_agg(r.answers) into n, v_answers from app.msf_responses r where r.campaign_id = c.id;
  -- the creator (before release) sees response counts only
  if not (is_reviewer or can_summary) then
    return jsonb_build_object('status', c.status, 'responses', n,
      'invited', (select count(*) from app.msf_invitations where campaign_id = c.id), 'summary', null);
  end if;
  if n < c.min_group_size then
    return jsonb_build_object('status', c.status, 'responses', n, 'suppressed', true,
      'reason', format('Fewer than %s responses — results are not shown.', c.min_group_size));
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('group', g.respondent_group, 'n', g.n,
           'items', case when g.n >= c.min_group_size then app.msf_item_stats(def, g.a) end,
           'suppressed', g.n < c.min_group_size) order by g.respondent_group), '[]'::jsonb)
    into groups
    from (select r.respondent_group, count(*) n, array_agg(r.answers) a from app.msf_responses r where r.campaign_id = c.id group by r.respondent_group) g;
  return jsonb_build_object('status', c.status, 'responses', n, 'subject_capacity', c.subject_capacity,
    'items', app.msf_item_stats(def, v_answers), 'by_group', groups,
    'comments', case when is_reviewer then
        (select coalesce(jsonb_agg(jsonb_build_object('id', r.id || ':' || e.key, 'field', e.key, 'text', e.value #>> '{}')), '[]'::jsonb)
         from app.msf_responses r, jsonb_each(r.narrative) e where r.campaign_id = c.id and length(e.value #>> '{}') > 0)
      else c.released_comments end,
    'view', case when is_reviewer then 'reviewer' else 'released_summary' end);
end $$;

create or replace function public.release_msf(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); c app.msf_campaigns; n int; kept jsonb;
begin
  select * into c from app.msf_campaigns where id = (p->>'campaign_id')::uuid for update;
  if not found or c.reviewer_id is distinct from me or c.subject_id = me then
    raise exception 'Only the independent reviewer can release' using errcode = 'PT403';
  end if;
  select count(*) into n from app.msf_responses where campaign_id = c.id;
  if n < c.min_group_size then raise exception 'Too few responses to release (% of %)', n, c.min_group_size using errcode = 'PT409'; end if;
  -- the reviewer chooses which comments are shared (identifying ones are left out); text is copied, never the respondent
  select coalesce(jsonb_agg(jsonb_build_object('field', e.key, 'text', e.value #>> '{}')), '[]'::jsonb) into kept
    from app.msf_responses r, jsonb_each(r.narrative) e
   where r.campaign_id = c.id and (r.id || ':' || e.key) in (select jsonb_array_elements_text(coalesce(p->'approved_comment_ids', '[]'::jsonb)));
  update app.msf_campaigns set status = 'released', released_at = now(), released_comments = kept where id = c.id;
  if c.requirement_id is not null then
    update app.requirements set status = 'completed', completed_at = now() where id = c.requirement_id and status = 'open';
  end if;
  perform app.notify(c.subject_id, 'msf', 'A feedback summary is available', '#/msf/' || c.id);
  perform app.log('release_msf', 'msf_campaign', c.id::text, jsonb_build_object('responses', n));
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.my_msf(p jsonb default '{}'::jsonb) returns jsonb
language sql stable security invoker set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'template_code', c.template_code, 'period_label', c.period_label,
     'status', c.status, 'closes_on', c.closes_on, 'subject', (select full_name from app.people where id = c.subject_id),
     'about_me', c.subject_id = app.me(), 'i_review', c.reviewer_id = app.me(), 'i_created', c.created_by = app.me())
     order by c.created_at desc), '[]'::jsonb)
  from app.msf_campaigns c
$$;

-- ================================================================ learning contracts (Form 13)
create or replace function public.open_contract(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); ra app.rotation_assignments; v_code text; cid uuid;
begin
  select * into ra from app.rotation_assignments where id = (p->>'rotation_id')::uuid;
  if not found or not (ra.resident_id = me or app.person_is_officer_for(me, ra.resident_id)) then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  select ar.contract_template into v_code from app.rotation_areas ar where ar.code = ra.area_code;
  if v_code is null then raise exception 'This rotation has no learning contract' using errcode = '22023'; end if;
  select id into cid from app.contracts where rotation_id = ra.id;
  if cid is null then
    insert into app.contracts (resident_id, rotation_id, template_code, template_version_id)
    values (ra.resident_id, ra.id, v_code, app.usable_version(v_code)) returning id into cid;
  end if;
  return jsonb_build_object('id', cid);
end $$;

-- Per row: recommended minimum (as printed), reported (encounters logged), certified, read-only / no-idea marks, unrecorded.
create or replace function public.get_contract(p jsonb) returns jsonb
language plpgsql stable security invoker set search_path = '' as $$
declare c app.contracts; ra app.rotation_assignments; def jsonb; me uuid := app.me();
begin
  select * into c from app.contracts where id = (p->>'id')::uuid;
  if not found then raise exception 'Learning contract not found' using errcode = 'PT404'; end if;
  select * into ra from app.rotation_assignments where id = c.rotation_id;
  select definition into def from app.template_versions where id = c.template_version_id;
  return jsonb_build_object(
    'id', c.id, 'status', c.status, 'template_code', c.template_code, 'title', def->>'title', 'source_file', def->>'source_file',
    'review_status', (select review_status from app.template_versions where id = c.template_version_id),
    'resident', (select full_name from app.people where id = c.resident_id), 'resident_id', c.resident_id,
    'year_level', app.resident_year_level(c.resident_id, ra.starts_on),
    'rotation', jsonb_build_object('area', (select name from app.rotation_areas where code = ra.area_code), 'starts_on', ra.starts_on, 'ends_on', ra.ends_on),
    'blocks', def->'blocks', 'signoffs_template', def->'signoffs',
    'rows', coalesce((select jsonb_object_agg(g.row_key, g.obj) from (select e.row_key, jsonb_build_object(
        'reported', count(*) filter (where e.mark = 'encountered'),
        'certified', count(*) filter (where e.mark = 'encountered' and e.certified_by is not null),
        'read_only', bool_or(e.mark = 'read_only'), 'no_idea', bool_or(e.mark = 'no_idea'),
        'entries', jsonb_agg(jsonb_build_object('id', e.id, 'mark', e.mark, 'encounter_ref', e.encounter_ref, 'encounter_date', e.encounter_date,
                    'certified', e.certified_by is not null, 'certified_by', (select full_name from app.people where id = e.certified_by))
                    order by e.logged_at)) as obj
      from app.contract_entries e where e.contract_id = c.id group by e.row_key) g), '{}'::jsonb),
    'signoffs', coalesce((select jsonb_agg(jsonb_build_object('stage', s.stage, 'slot', s.signer_slot, 'label', s.signer_label,
        'name', (select full_name from app.people where id = s.person_id), 'discussed_on', s.discussed_on, 'signed_at', s.signed_at) order by s.stage, s.signer_slot)
      from app.contract_signoffs s where s.contract_id = c.id), '[]'::jsonb),
    'additional_goals', c.additional_goals,
    'can', jsonb_build_object('log', c.resident_id = me and c.status <> 'final_signed',
      'certify', app.person_can_evaluate(me, c.resident_id, least(ra.ends_on, greatest(ra.starts_on, current_date))) and c.status <> 'final_signed'));
end $$;

create or replace function public.log_contract_entry(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); c app.contracts; def jsonb; eid uuid; m app.contract_mark := (p->>'mark')::app.contract_mark;
begin
  select * into c from app.contracts where id = (p->>'contract_id')::uuid;
  if not found or c.resident_id <> me then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  if c.status = 'final_signed' then raise exception 'The contract is completed and locked' using errcode = 'PT409'; end if;
  select definition into def from app.template_versions where id = c.template_version_id;
  if not exists (select 1 from jsonb_array_elements(def->'blocks') b, jsonb_array_elements(b.value->'rows') r
                 where b.value->>'type' = 'case_table' and r.value->>'key' = p->>'row_key' and r.value->>'kind' = 'item') then
    raise exception 'Unknown row' using errcode = '22023';
  end if;
  begin
    insert into app.contract_entries (contract_id, row_key, mark, encounter_ref, encounter_date, logged_by)
    values (c.id, p->>'row_key', m, nullif(p->>'encounter_ref', ''), (p->>'encounter_date')::date, me) returning id into eid;
  exception
    when unique_violation then raise exception 'That case is already linked to this row' using errcode = 'PT409';
    when check_violation then raise exception 'An encountered case needs a valid case code' using errcode = '22023';
  end;
  return jsonb_build_object('id', eid);
end $$;

create or replace function public.remove_contract_entry(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me();
begin
  delete from app.contract_entries e using app.contracts c
   where e.id = (p->>'id')::uuid and c.id = e.contract_id and c.resident_id = me and e.certified_by is null and c.status <> 'final_signed';
  if not found then raise exception 'Only your own uncertified entries can be removed' using errcode = 'PT409'; end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.certify_contract_entries(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); c app.contracts; ra app.rotation_assignments; n int;
begin
  select * into c from app.contracts where id = (p->>'contract_id')::uuid;
  if not found then raise exception 'Not found' using errcode = 'PT404'; end if;
  select * into ra from app.rotation_assignments where id = c.rotation_id;
  if not app.person_can_evaluate(me, c.resident_id, least(ra.ends_on, greatest(ra.starts_on, current_date))) then
    raise exception 'Only an evaluator assigned to this rotation can certify' using errcode = 'PT403';
  end if;
  update app.contract_entries set certified_by = me, certified_at = now()
   where contract_id = c.id and mark = 'encountered' and certified_by is null
     and id in (select (jsonb_array_elements_text(p->'entry_ids'))::uuid);
  get diagnostics n = row_count;
  perform app.log('certify_contract', 'contract', c.id::text, jsonb_build_object('entries', n));
  return jsonb_build_object('certified', n);
end $$;

create or replace function public.sign_contract(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); c app.contracts; ra app.rotation_assignments; def jsonb; v_stage text := p->>'stage';
        v_slot int := (p->>'slot')::int; lbl text; sec text; ok boolean;
begin
  select * into c from app.contracts where id = (p->>'contract_id')::uuid for update;
  if not found then raise exception 'Not found' using errcode = 'PT404'; end if;
  select * into ra from app.rotation_assignments where id = c.rotation_id;
  select definition into def from app.template_versions where id = c.template_version_id;
  select s.value->'signers'->>(v_slot - 1) into lbl from jsonb_array_elements(def->'signoffs') s where s.value->>'stage' = v_stage;
  if lbl is null then raise exception 'No such signature line' using errcode = '22023'; end if;
  if v_stage = 'final' and c.status <> 'initial_signed' then raise exception 'Complete the initial discussion sign-off first' using errcode = 'PT409'; end if;
  if v_stage = 'initial' and c.status <> 'open' then raise exception 'The initial sign-off is already complete' using errcode = 'PT409'; end if;
  select section into sec from app.rotation_areas where code = ra.area_code;
  ok := case v_slot
    when 1 then me = c.resident_id
    when 2 then app.person_can_evaluate(me, c.resident_id, least(ra.ends_on, greatest(ra.starts_on, current_date)))
    else me <> c.resident_id and (exists (select 1 from app.role_assignments r where r.person_id = me and r.role = 'section_head'
                                     and r.revoked_at is null and r.section is not distinct from sec)
                               or app.has_role('chair') or app.has_role('training_officer')) end;
  if not ok then raise exception 'You are not the signatory for "%"', lbl using errcode = 'PT403'; end if;
  insert into app.contract_signoffs (contract_id, stage, signer_slot, signer_label, person_id, discussed_on)
  values (c.id, v_stage, v_slot, lbl, me, coalesce((p->>'discussed_on')::date, current_date))
  on conflict (contract_id, stage, signer_slot) do nothing;
  if not found then raise exception 'That line is already signed' using errcode = 'PT409'; end if;
  if (select count(*) from app.contract_signoffs where contract_id = c.id and contract_signoffs.stage = v_stage)
     >= jsonb_array_length((select s.value->'signers' from jsonb_array_elements(def->'signoffs') s where s.value->>'stage' = v_stage)) then
    update app.contracts set status = case v_stage when 'initial' then 'initial_signed' else 'final_signed' end where id = c.id;
  end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.update_contract_goals(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me();
begin
  update app.contracts set additional_goals = left(p->>'additional_goals', 4000)
   where id = (p->>'contract_id')::uuid and resident_id = me and status <> 'final_signed';
  if not found then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.my_contracts(p jsonb default '{}'::jsonb) returns jsonb
language sql stable security invoker set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'status', c.status, 'template_code', c.template_code,
     'area', (select name from app.rotation_areas where code = ra.area_code), 'starts_on', ra.starts_on, 'ends_on', ra.ends_on,
     'resident', (select full_name from app.people where id = c.resident_id)) order by ra.starts_on desc), '[]'::jsonb)
  from app.contracts c join app.rotation_assignments ra on ra.id = c.rotation_id
  where p->>'resident_id' is null or c.resident_id = (p->>'resident_id')::uuid
$$;

-- ================================================================ exam results (authorized staff; a second person verifies)
create or replace function public.enter_exam_result(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); eid uuid;
begin
  if not app.person_is_officer_for(me, (p->>'resident_id')::uuid) then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  insert into app.exam_results (resident_id, exam_kind, academic_year_id, month_no, held_on, score, max_score, entered_by)
  values ((p->>'resident_id')::uuid, p->>'exam_kind', coalesce((p->>'academic_year_id')::uuid, app.current_ay((p->>'held_on')::date)),
          (p->>'month_no')::smallint, (p->>'held_on')::date, (p->>'score')::numeric, (p->>'max_score')::numeric, me)
  returning id into eid;
  perform app.log('enter_exam', 'exam_result', eid::text);
  return jsonb_build_object('id', eid);
end $$;

create or replace function public.verify_exam_result(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); e app.exam_results;
begin
  select * into e from app.exam_results where id = (p->>'id')::uuid for update;
  if not found or not app.person_is_officer_for(me, e.resident_id) then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  if e.entered_by = me then raise exception 'A different person must verify the entry' using errcode = 'PT403'; end if;
  update app.exam_results set verified_by = me, verified_at = now() where id = e.id and verified_by is null;
  return jsonb_build_object('ok', true);
end $$;

revoke execute on all functions in schema public from public, anon;
grant execute on all functions in schema public to authenticated;
revoke execute on all functions in schema app from public, anon;
grant execute on all functions in schema app to authenticated;
