-- Evaluation workflow API (public schema, called as /rest/v1/rpc/<name> with a JSON body).
-- Write functions are security definer and check the caller explicitly; read functions are security invoker so that
-- row-level security decides what comes back. Errors use SQLSTATE PTnnn, which PostgREST turns into HTTP status nnn.

create or replace function app.require_me() returns uuid
language plpgsql stable security definer set search_path = '' as $$
declare v uuid := app.me();
begin
  if v is null then raise exception 'Not signed in or account inactive' using errcode = 'PT401'; end if;
  return v;
end $$;

create or replace function app.log(p_action text, p_entity text, p_id text, p_detail jsonb default null)
returns void language sql security definer set search_path = '' as $$
  insert into app.audit_log (actor_id, action, entity, entity_id, detail) values (app.me(), p_action, p_entity, p_id, p_detail)
$$;

create or replace function app.notify(p_person uuid, p_kind text, p_title text, p_link text)
returns void language sql security definer set search_path = '' as $$
  insert into app.notifications (person_id, kind, title, link) values (p_person, p_kind, p_title, p_link)
$$;

create or replace function app.setting(p_key text) returns jsonb
language sql stable security definer set search_path = '' as $$
  select value from app.settings where key = p_key
$$;

-- Template version that new work must use: the published one, or (demo mode only) the newest unpublished one.
create or replace function app.usable_version(p_code text) returns uuid
language plpgsql stable security definer set search_path = '' as $$
declare v uuid;
begin
  select id into v from app.template_versions
   where template_code = p_code and review_status = 'published' order by version desc limit 1;
  if v is null and coalesce((app.setting('environment')->>'mode'), 'demo') = 'demo' then
    select id into v from app.template_versions
     where template_code = p_code and review_status in ('needs_review', 'extracted_unverified', 'verified')
     order by version desc limit 1;
  end if;
  if v is null then
    raise exception 'Template % is not published yet (open review flags must be resolved first)', p_code using errcode = 'PT409';
  end if;
  return v;
end $$;

create or replace function app.event(p_id uuid, p_action text, p_from app.assessment_status, p_to app.assessment_status, p_note text default null)
returns void language sql security definer set search_path = '' as $$
  insert into app.assessment_events (assessment_id, actor_id, action, from_status, to_status, note)
  values (p_id, app.me(), p_action, p_from, p_to, p_note)
$$;

-- Lock a row and check the caller's expected row_version (stale edits are rejected, not merged).
create or replace function app.lock_assessment(p_id uuid, p_expected int) returns app.assessments
language plpgsql security definer set search_path = '' as $$
declare a app.assessments;
begin
  select * into a from app.assessments where id = p_id for update;
  if not found then raise exception 'Evaluation not found' using errcode = 'PT404'; end if;
  if p_expected is null or a.row_version <> p_expected then
    raise exception 'This evaluation was changed elsewhere (version % on the server, % on your screen). Reload to continue.',
      a.row_version, p_expected using errcode = 'PT409';
  end if;
  return a;
end $$;

create or replace function app.next_actor(a app.assessments) returns text
language sql stable set search_path = '' as $$
  select case a.status
    when 'requested' then 'evaluator' when 'accepted' then 'evaluator' when 'in_progress' then 'evaluator'
    when 'draft' then 'evaluator' when 'returned' then 'resident'
    when 'signed' then case when exists (select 1 from app.templates t where t.code = a.template_code
                                          and t.completion_condition = 'signed') then 'none' else 'evaluator' end
    when 'released' then case when exists (select 1 from app.templates t where t.code = a.template_code
                                            and t.completion_condition = 'acknowledged') then 'resident' else 'none' end
    else 'none' end
$$;

create or replace function app.resident_year_level(p_resident uuid, p_on date default current_date) returns smallint
language sql stable security definer set search_path = '' as $$
  select y.year_level from app.resident_year_levels y
  where y.resident_id = p_resident and y.academic_year_id = app.current_ay(p_on)
$$;

create or replace function app.rotation_on(p_resident uuid, p_on date) returns uuid
language sql stable security definer set search_path = '' as $$
  select id from app.rotation_assignments
  where resident_id = p_resident and status = 'active' and p_on between starts_on and ends_on
  order by starts_on desc limit 1
$$;

-- ================================================================ session
create or replace function public.whoami(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v uuid := app.require_me();
begin
  return (select jsonb_build_object(
    'person', jsonb_build_object('id', pe.id, 'full_name', pe.full_name, 'display_title', pe.display_title, 'email', pe.email),
    'roles', coalesce((select jsonb_agg(jsonb_build_object('role', r.role, 'section', r.section, 'starts_on', r.starts_on,
                                                           'ends_on', r.ends_on) order by r.role)
                       from app.role_assignments r
                       where r.person_id = v and r.revoked_at is null and r.starts_on <= current_date
                         and (r.ends_on is null or r.ends_on >= current_date)), '[]'::jsonb),
    'resident', (select jsonb_build_object('resident_code', rs.resident_code, 'year_level', app.resident_year_level(v),
                                           'section', app.resident_section(v))
                 from app.residents rs where rs.person_id = v),
    'environment', app.setting('environment'),
    'server_time', now())
  from app.people pe where pe.id = v);
end $$;

-- ================================================================ resident actions
create or replace function public.eligible_evaluators(p jsonb) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v uuid := app.require_me(); r uuid := coalesce((p->>'resident_id')::uuid, v);
        d date := coalesce((p->>'on')::date, current_date);
begin
  if r <> v and not app.can_oversee(r) then
    raise exception 'Not allowed' using errcode = 'PT403';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', pe.id, 'full_name', pe.full_name, 'display_title', pe.display_title,
             'is_rotation_supervisor', exists (select 1 from app.rotation_assignments ra where ra.resident_id = r
                and ra.supervisor_id = pe.id and ra.status = 'active' and d between ra.starts_on and ra.ends_on))
           order by pe.full_name)
    from app.people pe where pe.active and app.person_can_evaluate(pe.id, r, d)), '[]'::jsonb);
end $$;

create or replace function public.request_assessment(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v uuid := app.require_me(); a app.assessments; ev uuid := (p->>'evaluator_id')::uuid;
  d date := coalesce((p->>'encounter_date')::date, current_date); req app.requirements; tcode text := p->>'template_code';
  tok uuid := (p->>'client_token')::uuid; tv uuid;
begin
  if tok is null then raise exception 'client_token is required' using errcode = '22023'; end if;
  -- idempotent: the same tap sent twice returns the first request
  select * into a from app.assessments where started_by = 'resident' and client_token = tok;
  if found then
    if a.resident_id <> v then raise exception 'Not allowed' using errcode = 'PT403'; end if;
    return jsonb_build_object('id', a.id, 'request_code', a.request_code, 'duplicate', true, 'row_version', a.row_version);
  end if;
  if not exists (select 1 from app.residents where person_id = v) then
    raise exception 'Only residents can request evaluations' using errcode = 'PT403';
  end if;
  if p ? 'requirement_id' and p->>'requirement_id' is not null then
    select * into req from app.requirements where id = (p->>'requirement_id')::uuid;
    if not found or req.resident_id <> v then raise exception 'Requirement not found' using errcode = 'PT404'; end if;
    if req.status <> 'open' then raise exception 'This requirement is already %', req.status using errcode = 'PT409'; end if;
    select r.template_code into tcode from app.requirement_rules r where r.id = req.rule_id;
  end if;
  if tcode is null or not exists (select 1 from app.templates where code = tcode
                                  and kind in ('assessment', 'dops')) then
    raise exception 'This form is not requested from an evaluator' using errcode = '22023';
  end if;
  if d > current_date + 30 or d < current_date - 120 then
    raise exception 'Encounter date must be within the last 120 days' using errcode = '22023';
  end if;
  if not app.person_can_evaluate(ev, v, d) then
    raise exception 'That person is not an assigned evaluator for you on %', d using errcode = 'PT403';
  end if;
  if tcode = 'F07-DOPS' and coalesce(p->>'skill_key', '') = '' then
    raise exception 'Choose the procedure for DOPS' using errcode = '22023';
  end if;
  tv := app.usable_version(tcode);
  begin
    insert into app.assessments (request_code, template_code, template_version_id, resident_id, evaluator_id,
      requirement_id, rotation_id, year_level, encounter_ref, encounter_date, resident_note, evaluation_type, skill_key,
      status, started_by, client_token, due_on)
    values ('EV-' || to_char(now() at time zone 'Asia/Manila', 'YYYY') || '-' || lpad(nextval('app.request_no_seq')::text, 5, '0'),
      tcode, tv, v, ev, req.id, app.rotation_on(v, d), app.resident_year_level(v, d), nullif(p->>'encounter_ref', ''), d,
      nullif(p->>'resident_note', ''), nullif(p->>'evaluation_type', ''), nullif(p->>'skill_key', ''),
      'requested', 'resident', tok, coalesce(req.due_on, current_date + 7))
    returning * into a;
  exception when unique_violation then
    raise exception 'You already have an open request for this requirement with this evaluator' using errcode = 'PT409';
  end;
  perform app.event(a.id, 'requested', null, 'requested');
  perform app.notify(ev, 'request', 'Evaluation request ' || a.request_code || ' is waiting for you', '#/evaluate/' || a.id);
  perform app.log('request', 'assessment', a.id::text, jsonb_build_object('template', tcode));
  return jsonb_build_object('id', a.id, 'request_code', a.request_code, 'duplicate', false, 'row_version', a.row_version);
end $$;

create or replace function public.cancel_request(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v uuid := app.require_me(); a app.assessments;
begin
  a := app.lock_assessment((p->>'id')::uuid, (p->>'row_version')::int);
  if a.resident_id <> v and not app.person_is_officer_for(v, a.resident_id) then
    raise exception 'Not allowed' using errcode = 'PT403';
  end if;
  if a.status not in ('requested', 'accepted', 'returned') then
    raise exception 'Only unscored requests can be cancelled' using errcode = 'PT409';
  end if;
  update app.assessments set status = 'cancelled', row_version = row_version + 1, updated_at = now() where id = a.id;
  perform app.event(a.id, 'cancelled', a.status, 'cancelled', nullif(p->>'reason', ''));
  perform app.notify(a.evaluator_id, 'cancelled', 'Request ' || a.request_code || ' was cancelled', null);
  return jsonb_build_object('ok', true);
end $$;

-- Resident edits resident-owned fields while the request is with them (requested or returned for correction).
create or replace function public.update_request(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v uuid := app.require_me(); a app.assessments; nxt app.assessment_status;
begin
  a := app.lock_assessment((p->>'id')::uuid, (p->>'row_version')::int);
  if a.resident_id <> v then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  if a.status not in ('requested', 'returned') then
    raise exception 'This request is with the evaluator and cannot be edited now' using errcode = 'PT409';
  end if;
  nxt := case when a.status = 'returned' then 'accepted'::app.assessment_status else a.status end;
  update app.assessments set
    encounter_ref = coalesce(nullif(p->>'encounter_ref', ''), encounter_ref),
    encounter_date = coalesce((p->>'encounter_date')::date, encounter_date),
    resident_note = case when p ? 'resident_note' then nullif(p->>'resident_note', '') else resident_note end,
    status = nxt, return_reason = case when nxt <> a.status then null else return_reason end,
    row_version = row_version + 1, updated_at = now()
  where id = a.id returning * into a;
  if nxt <> 'requested' then
    perform app.event(a.id, 'resubmitted', 'returned', nxt);
    perform app.notify(a.evaluator_id, 'resubmitted', 'Request ' || a.request_code || ' was corrected by the resident', '#/evaluate/' || a.id);
  end if;
  return jsonb_build_object('ok', true, 'row_version', a.row_version);
end $$;

create or replace function public.acknowledge(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v uuid := app.require_me(); a app.assessments;
begin
  a := app.lock_assessment((p->>'id')::uuid, (p->>'row_version')::int);
  if a.resident_id <> v then raise exception 'Only the resident can acknowledge' using errcode = 'PT403'; end if;
  if a.status <> 'released' then raise exception 'Nothing to acknowledge yet' using errcode = 'PT409'; end if;
  insert into app.signatures (assessment_id, version, person_id, signer_role, kind, statement)
  values (a.id, a.signed_version, v, 'resident', 'acknowledgement',
          'I acknowledge receipt of this evaluation and its feedback. Acknowledgement means receipt, not agreement.');
  update app.assessments set status = 'acknowledged', acknowledged_at = now(), row_version = row_version + 1,
         updated_at = now() where id = a.id returning * into a;
  perform app.event(a.id, 'acknowledged', 'released', 'acknowledged');
  perform app.apply_credit(a.id);
  perform app.notify(a.evaluator_id, 'acknowledged', 'Resident acknowledged ' || a.request_code, null);
  return jsonb_build_object('ok', true, 'row_version', a.row_version + 0);
end $$;

-- ================================================================ evaluator actions
create or replace function public.respond_request(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v uuid := app.require_me(); a app.assessments; decision text := p->>'decision';
begin
  a := app.lock_assessment((p->>'id')::uuid, (p->>'row_version')::int);
  if a.evaluator_id <> v then raise exception 'This request is not assigned to you' using errcode = 'PT403'; end if;
  if a.status <> 'requested' then raise exception 'This request was already answered' using errcode = 'PT409'; end if;
  if decision = 'accept' then
    update app.assessments set status = 'accepted', row_version = row_version + 1, updated_at = now() where id = a.id;
    perform app.event(a.id, 'accepted', 'requested', 'accepted');
    perform app.notify(a.resident_id, 'accepted', 'Your request ' || a.request_code || ' was accepted', '#/item/' || a.id);
  elsif decision = 'decline' then
    if length(trim(coalesce(p->>'reason', ''))) < 3 then
      raise exception 'Give a reason for declining' using errcode = '22023';
    end if;
    update app.assessments set status = 'declined', decline_reason = p->>'reason', row_version = row_version + 1,
           updated_at = now() where id = a.id;
    perform app.event(a.id, 'declined', 'requested', 'declined', p->>'reason');
    perform app.notify(a.resident_id, 'declined', 'Your request ' || a.request_code || ' was declined — choose another evaluator', '#/item/' || a.id);
  else
    raise exception 'decision must be accept or decline' using errcode = '22023';
  end if;
  perform app.log('respond_' || decision, 'assessment', a.id::text);
  return jsonb_build_object('ok', true, 'row_version', a.row_version + 1);
end $$;

-- "Evaluate now": an assigned evaluator opens a form for a resident without a prior request.
create or replace function public.start_evaluation(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v uuid := app.require_me(); r uuid := (p->>'resident_id')::uuid; a app.assessments;
        d date := coalesce((p->>'encounter_date')::date, current_date); tok uuid := (p->>'client_token')::uuid;
        tcode text := p->>'template_code'; req uuid := nullif(p->>'requirement_id', '')::uuid;
begin
  if tok is null then raise exception 'client_token is required' using errcode = '22023'; end if;
  select * into a from app.assessments where started_by = 'evaluator' and client_token = tok;
  if found then
    if a.evaluator_id <> v then raise exception 'Not allowed' using errcode = 'PT403'; end if;
    return jsonb_build_object('id', a.id, 'request_code', a.request_code, 'duplicate', true, 'row_version', a.row_version);
  end if;
  if not app.person_can_evaluate(v, r, d) then
    raise exception 'You are not assigned to evaluate this resident on %', d using errcode = 'PT403';
  end if;
  if not exists (select 1 from app.templates where code = tcode and kind in ('assessment', 'dops')) then
    raise exception 'Unknown evaluation form' using errcode = '22023';
  end if;
  if req is not null and not exists (select 1 from app.requirements q join app.requirement_rules rr on rr.id = q.rule_id
                                     where q.id = req and q.resident_id = r and q.status = 'open' and rr.template_code = tcode) then
    raise exception 'That requirement is not open for this resident and form' using errcode = 'PT409';
  end if;
  insert into app.assessments (request_code, template_code, template_version_id, resident_id, evaluator_id, requirement_id,
    rotation_id, year_level, encounter_ref, encounter_date, evaluation_type, skill_key, status, started_by, client_token, due_on)
  values ('EV-' || to_char(now() at time zone 'Asia/Manila', 'YYYY') || '-' || lpad(nextval('app.request_no_seq')::text, 5, '0'),
    tcode, app.usable_version(tcode), r, v, req, app.rotation_on(r, d), app.resident_year_level(r, d),
    nullif(p->>'encounter_ref', ''), d, nullif(p->>'evaluation_type', ''), nullif(p->>'skill_key', ''),
    'draft', 'evaluator', tok, current_date + 7)
  returning * into a;
  perform app.event(a.id, 'started', null, 'draft');
  perform app.log('start_evaluation', 'assessment', a.id::text);
  return jsonb_build_object('id', a.id, 'request_code', a.request_code, 'duplicate', false, 'row_version', a.row_version);
end $$;

create or replace function public.save_draft(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v uuid := app.require_me(); a app.assessments; def jsonb; resp jsonb := coalesce(p->'responses', '{}'::jsonb);
        skill text;
begin
  a := app.lock_assessment((p->>'id')::uuid, (p->>'row_version')::int);
  if a.evaluator_id <> v then raise exception 'Only the assigned evaluator can edit this' using errcode = 'PT403'; end if;
  if a.status not in ('draft', 'accepted', 'in_progress') then
    raise exception 'This evaluation is % and cannot be edited', a.status using errcode = 'PT409';
  end if;
  select definition into def from app.template_versions where id = a.template_version_id;
  skill := coalesce(resp->>'skill', a.skill_key);
  perform app.validate_responses(def, resp, skill);
  insert into app.assessment_drafts (assessment_id, responses, saved_at, saved_by) values (a.id, resp, now(), v)
  on conflict (assessment_id) do update set responses = excluded.responses, saved_at = now(), saved_by = v;
  update app.assessments set status = case when status = 'draft' then 'draft'::app.assessment_status else 'in_progress'::app.assessment_status end,
         evaluation_type = coalesce(nullif(resp->>'evaluation_type', ''), evaluation_type),
         skill_key = coalesce(skill, skill_key),
         row_version = row_version + 1, updated_at = now()
   where id = a.id returning * into a;
  return jsonb_build_object('ok', true, 'row_version', a.row_version, 'saved_at', now(),
                            'computed', app.compute(def, resp, skill));
end $$;

create or replace function public.return_to_resident(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v uuid := app.require_me(); a app.assessments;
begin
  a := app.lock_assessment((p->>'id')::uuid, (p->>'row_version')::int);
  if a.evaluator_id <> v then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  if a.status not in ('accepted', 'in_progress') or a.started_by <> 'resident' then
    raise exception 'Only an open resident request can be returned' using errcode = 'PT409';
  end if;
  if length(trim(coalesce(p->>'reason', ''))) < 3 then raise exception 'Say what needs correcting' using errcode = '22023'; end if;
  update app.assessments set status = 'returned', return_reason = p->>'reason', row_version = row_version + 1,
         updated_at = now() where id = a.id;
  perform app.event(a.id, 'returned', a.status, 'returned', p->>'reason');
  perform app.notify(a.resident_id, 'returned', 'Request ' || a.request_code || ' needs a correction from you', '#/item/' || a.id);
  return jsonb_build_object('ok', true, 'row_version', a.row_version + 1);
end $$;

-- Sign: validates, computes, writes an immutable version and the evaluator's attestation, then releases per policy.
create or replace function public.sign_assessment(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v uuid := app.require_me(); a app.assessments; def jsonb; resp jsonb; comp jsonb; skill text; ver int;
  sec jsonb; release_now boolean; statement text; prev app.assessment_status;
begin
  a := app.lock_assessment((p->>'id')::uuid, (p->>'row_version')::int);
  if a.evaluator_id <> v then raise exception 'Only the assigned evaluator can sign. Nobody can sign for someone else.' using errcode = 'PT403'; end if;
  if a.status not in ('draft', 'accepted', 'in_progress') then
    raise exception 'This evaluation is % and cannot be signed again', a.status using errcode = 'PT409';
  end if;
  if coalesce((p->>'attest')::boolean, false) is not true then
    raise exception 'Confirm the attestation to sign' using errcode = '22023';
  end if;
  if not app.person_can_evaluate(v, a.resident_id, coalesce(a.encounter_date, current_date)) then
    raise exception 'Your evaluator assignment for this resident has ended' using errcode = 'PT403';
  end if;
  select definition into def from app.template_versions where id = a.template_version_id;
  resp := coalesce(p->'responses', (select responses from app.assessment_drafts where assessment_id = a.id), '{}'::jsonb);
  skill := coalesce(resp->>'skill', a.skill_key);
  perform app.validate_responses(def, resp, skill);
  if def->'header_fields' @> '[{"key":"evaluation_type"}]' and coalesce(resp->>'evaluation_type', a.evaluation_type) is null then
    raise exception 'Choose Formative or Summative' using errcode = '22023';
  end if;
  comp := app.compute(def, resp, skill);
  -- something must have been assessed, and every completed scored section needs its feedback
  if comp->>'outcome' = 'incomplete' and not (comp ? 'sections' and exists (
       select 1 from jsonb_each(comp->'sections') s where (s.value->>'complete')::boolean)) and not (def ? 'skills') then
    raise exception 'Score at least one complete section before signing' using errcode = '22023';
  end if;
  for sec in select value from jsonb_array_elements(coalesce(def->'sections', '[]'::jsonb)) loop
    if (comp->'sections'->(sec->>'key')->>'complete')::boolean
       and sec->'fields' @> '[{"key":"feedback"}]'
       and length(trim(coalesce(resp->'text'->>((sec->>'key') || '.feedback'), ''))) = 0 then
      raise exception 'Write feedback for "%"', sec->>'title' using errcode = '22023';
    end if;
  end loop;
  if def->'fields' @> '[{"key":"overall_feedback","required":true}]'
     and length(trim(coalesce(resp->'text'->>'overall_feedback', ''))) = 0 then
    raise exception 'Write the over-all feedback' using errcode = '22023';
  end if;
  if def ? 'skills' then
    if (comp->>'step_missed')::boolean and coalesce(resp->>'evaluation_type', a.evaluation_type) = 'summative' then
      -- allowed to sign, but the attempt cannot count: the form says a missed step means repeat
      null;
    end if;
    if coalesce(resp->>'evaluation_type', a.evaluation_type) = 'summative' and
       (select count(distinct step) from app.dops_teaching t where t.resident_id = a.resident_id and t.skill_key = skill) < 4 then
      raise exception 'Summative DOPS needs the four teaching steps recorded first' using errcode = 'PT409';
    end if;
    if comp->>'category' = 'mandatory' and resp->>'assistance' is distinct from 'without_assist'
       and coalesce(resp->>'evaluation_type', a.evaluation_type) = 'summative' then
      comp := comp || '{"assisted_mandatory": true}'::jsonb;
    end if;
  end if;
  prev := a.status;
  ver := coalesce(a.signed_version, 0) + 1;
  statement := 'I personally observed/assessed this resident and this record is accurate. Signed as '
               || (select full_name from app.people where id = v) || '.';
  insert into app.assessment_versions (assessment_id, version, template_version_id, responses, computed, signed_by,
    signer_role, attestation, correction_reason)
  values (a.id, ver, a.template_version_id, resp, comp, v, 'evaluator', statement,
          case when ver > 1 then (select note from app.assessment_events where assessment_id = a.id and action = 'reopened'
                                  order by at desc limit 1) end);
  insert into app.signatures (assessment_id, version, person_id, signer_role, kind, statement)
  values (a.id, ver, v, 'evaluator', 'attestation', statement);
  release_now := coalesce(app.setting('release_policy')->>'mode', 'on_sign') = 'on_sign';
  update app.assessments set
    status = case when release_now then 'released'::app.assessment_status else 'signed'::app.assessment_status end,
    signed_version = ver, signed_at = now(), released_at = case when release_now then now() end,
    acknowledged_at = null,
    evaluation_type = coalesce(nullif(resp->>'evaluation_type', ''), evaluation_type), skill_key = skill,
    outcome = comp->>'outcome', row_version = row_version + 1, updated_at = now()
  where id = a.id returning * into a;
  delete from app.assessment_drafts where assessment_id = a.id;
  perform app.event(a.id, 'signed', prev, 'signed', 'version ' || ver);
  if release_now then
    perform app.event(a.id, 'released', 'signed', 'released');
    perform app.notify(a.resident_id, 'released', 'Feedback for ' || a.request_code || ' is ready', '#/item/' || a.id);
  end if;
  perform app.apply_credit(a.id);
  perform app.log('sign', 'assessment', a.id::text, jsonb_build_object('version', ver));
  return jsonb_build_object('ok', true, 'row_version', a.row_version, 'status', a.status, 'version', ver, 'computed', comp);
end $$;

create or replace function public.release_feedback(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v uuid := app.require_me(); a app.assessments;
begin
  a := app.lock_assessment((p->>'id')::uuid, (p->>'row_version')::int);
  if a.evaluator_id <> v and not app.person_is_officer_for(v, a.resident_id) then
    raise exception 'Not allowed' using errcode = 'PT403';
  end if;
  if a.status <> 'signed' then raise exception 'Only signed evaluations can be released' using errcode = 'PT409'; end if;
  update app.assessments set status = 'released', released_at = now(), row_version = row_version + 1, updated_at = now()
   where id = a.id returning * into a;
  perform app.event(a.id, 'released', 'signed', 'released');
  perform app.notify(a.resident_id, 'released', 'Feedback for ' || a.request_code || ' is ready', '#/item/' || a.id);
  perform app.apply_credit(a.id);
  return jsonb_build_object('ok', true, 'row_version', a.row_version);
end $$;

-- Officer reopens a signed record for correction. The signed version stays; the re-sign creates version n+1.
create or replace function public.reopen_assessment(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v uuid := app.require_me(); a app.assessments; last_resp jsonb;
begin
  a := app.lock_assessment((p->>'id')::uuid, (p->>'row_version')::int);
  if not app.person_is_officer_for(v, a.resident_id) then
    raise exception 'Only the Training Officer (or a delegated assistant) can reopen a signed record' using errcode = 'PT403';
  end if;
  if a.status not in ('signed', 'released', 'acknowledged') then
    raise exception 'Only signed records can be reopened' using errcode = 'PT409';
  end if;
  if length(trim(coalesce(p->>'reason', ''))) < 5 then raise exception 'A reason is required' using errcode = '22023'; end if;
  select responses into last_resp from app.assessment_versions where assessment_id = a.id and version = a.signed_version;
  insert into app.assessment_drafts (assessment_id, responses, saved_by) values (a.id, last_resp, a.evaluator_id)
  on conflict (assessment_id) do update set responses = excluded.responses, saved_at = now();
  -- credit given by this record is withdrawn until it is signed again
  update app.requirements set status = 'open', completed_by = null, completed_at = null
   where completed_by = a.id and status = 'completed';
  update app.assessments set status = 'in_progress', credited = false, released_at = null, acknowledged_at = null,
         row_version = row_version + 1, updated_at = now() where id = a.id;
  perform app.event(a.id, 'reopened', a.status, 'in_progress', p->>'reason');
  perform app.notify(a.evaluator_id, 'reopened', 'Evaluation ' || a.request_code || ' was reopened for correction', '#/evaluate/' || a.id);
  perform app.log('reopen', 'assessment', a.id::text, jsonb_build_object('reason', p->>'reason'));
  return jsonb_build_object('ok', true, 'row_version', a.row_version + 1);
end $$;

create or replace function public.reassign_assessment(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v uuid := app.require_me(); a app.assessments; ev uuid := (p->>'evaluator_id')::uuid;
begin
  a := app.lock_assessment((p->>'id')::uuid, (p->>'row_version')::int);
  if not (app.person_is_officer_for(v, a.resident_id) or (a.resident_id = v and a.status = 'declined')) then
    raise exception 'Not allowed' using errcode = 'PT403';
  end if;
  if a.status not in ('requested', 'accepted', 'declined', 'expired', 'draft', 'in_progress') then
    raise exception 'A signed evaluation cannot be reassigned' using errcode = 'PT409';
  end if;
  if not app.person_can_evaluate(ev, a.resident_id, coalesce(a.encounter_date, current_date)) then
    raise exception 'The new evaluator is not assigned to this resident' using errcode = 'PT403';
  end if;
  delete from app.assessment_drafts where assessment_id = a.id;  -- the previous evaluator's private notes stay private
  update app.assessments set evaluator_id = ev, status = 'requested', decline_reason = null,
         row_version = row_version + 1, updated_at = now() where id = a.id;
  perform app.event(a.id, 'reassigned', a.status, 'requested', p->>'reason');
  perform app.notify(ev, 'request', 'Evaluation request ' || a.request_code || ' is waiting for you', '#/evaluate/' || a.id);
  perform app.notify(a.evaluator_id, 'reassigned', 'Request ' || a.request_code || ' was moved to another evaluator', null);
  return jsonb_build_object('ok', true, 'row_version', a.row_version + 1);
end $$;

-- Credit: one completed requirement per qualifying record; repeated attempts never add credit twice.
create or replace function app.apply_credit(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare a app.assessments; cond text; ready boolean; comp jsonb; qualifies boolean;
begin
  select * into a from app.assessments where id = p_id;
  select completion_condition into cond from app.templates where code = a.template_code;
  ready := case cond when 'signed' then a.status in ('signed', 'released', 'acknowledged')
                     when 'released' then a.status in ('released', 'acknowledged')
                     else a.status = 'acknowledged' end;
  if not ready then return; end if;
  select computed into comp from app.assessment_versions where assessment_id = a.id and version = a.signed_version;
  qualifies := case
    when a.template_code = 'F05-MINICEX' and coalesce((app.setting('minicex_credit')->>'requires_all_domains')::boolean, true)
      then coalesce((comp->>'all_sections_complete')::boolean, false)
    when comp->>'outcome' = 'incomplete' then false
    else true end;
  if not qualifies then return; end if;
  update app.assessments set credited = true where id = a.id and not credited;
  if a.requirement_id is not null then
    update app.requirements set status = 'completed', completed_by = a.id, completed_at = now()
     where id = a.requirement_id and status = 'open';
  end if;
end $$;

-- Requests past their due date by more than the configured grace period expire (an officer can reassign them).
create or replace function public.expire_overdue(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v uuid := app.require_me(); n int;
begin
  if not app.has_role('training_officer') then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  with x as (
    update app.assessments set status = 'expired', row_version = row_version + 1, updated_at = now()
     where status = 'requested'
       and due_on < current_date - coalesce((app.setting('request_expiry')->>'days_after_due')::int, 14)
    returning id)
  insert into app.assessment_events (assessment_id, actor_id, action, from_status, to_status)
  select id, v, 'expired', 'requested', 'expired' from x;
  get diagnostics n = row_count;
  return jsonb_build_object('expired', n);
end $$;

-- ================================================================ reads (security invoker: RLS applies)
create or replace function public.get_assessment(p jsonb) returns jsonb
language plpgsql stable security invoker set search_path = '' as $$
declare a app.assessments; me uuid := app.me(); out jsonb;
begin
  select * into a from app.assessments where id = (p->>'id')::uuid;
  if not found then raise exception 'Evaluation not found' using errcode = 'PT404'; end if;
  select jsonb_build_object(
    'id', a.id, 'request_code', a.request_code, 'status', a.status, 'next_actor', app.next_actor(a),
    'row_version', a.row_version, 'template_code', a.template_code, 'started_by', a.started_by,
    'resident', (select jsonb_build_object('id', pe.id, 'full_name', pe.full_name) from app.people pe where pe.id = a.resident_id),
    'evaluator', (select jsonb_build_object('id', pe.id, 'full_name', pe.full_name, 'display_title', pe.display_title)
                  from app.people pe where pe.id = a.evaluator_id),
    'year_level', a.year_level, 'encounter_ref', a.encounter_ref, 'encounter_date', a.encounter_date,
    'resident_note', a.resident_note, 'proposed_cases', to_jsonb(a.proposed_cases), 'evaluation_type', a.evaluation_type, 'skill_key', a.skill_key,
    'rotation', (select jsonb_build_object('area', ar.name, 'code', ar.code, 'starts_on', ra.starts_on, 'ends_on', ra.ends_on)
                 from app.rotation_assignments ra join app.rotation_areas ar on ar.code = ra.area_code where ra.id = a.rotation_id),
    'requirement', (select jsonb_build_object('id', q.id, 'label', rr.label, 'month_no', q.month_no, 'due_on', q.due_on, 'status', q.status)
                    from app.requirements q join app.requirement_rules rr on rr.id = q.rule_id where q.id = a.requirement_id),
    'due_on', a.due_on, 'decline_reason', a.decline_reason, 'return_reason', a.return_reason,
    'signed_version', a.signed_version, 'signed_at', a.signed_at, 'released_at', a.released_at,
    'acknowledged_at', a.acknowledged_at, 'outcome', case when a.released_at is not null or a.evaluator_id = me
                                                           or app.can_oversee(a.resident_id) then a.outcome end,
    'credited', a.credited,
    'template', (select jsonb_build_object('definition', tv.definition, 'version', tv.version, 'review_status', tv.review_status)
                 from app.template_versions tv where tv.id = a.template_version_id),
    'draft', (select jsonb_build_object('responses', d.responses, 'saved_at', d.saved_at) from app.assessment_drafts d where d.assessment_id = a.id),
    'versions', coalesce((select jsonb_agg(jsonb_build_object('version', v.version, 'responses', v.responses, 'computed', v.computed,
                                  'signed_at', v.signed_at, 'attestation', v.attestation, 'correction_reason', v.correction_reason)
                                  order by v.version)
                          from app.assessment_versions v where v.assessment_id = a.id), '[]'::jsonb),
    'signatures', coalesce((select jsonb_agg(jsonb_build_object('version', s.version, 'role', s.signer_role, 'kind', s.kind,
                                  'name', pe.full_name, 'signed_at', s.signed_at, 'statement', s.statement) order by s.signed_at)
                            from app.signatures s join app.people pe on pe.id = s.person_id where s.assessment_id = a.id), '[]'::jsonb),
    'events', coalesce((select jsonb_agg(jsonb_build_object('action', e.action, 'at', e.at, 'note', e.note,
                                  'by', (select full_name from app.people where id = e.actor_id)) order by e.at)
                        from app.assessment_events e where e.assessment_id = a.id), '[]'::jsonb),
    'can', jsonb_build_object(
      'edit', a.evaluator_id = me and a.status in ('draft', 'accepted', 'in_progress'),
      'respond', a.evaluator_id = me and a.status = 'requested',
      'return', a.evaluator_id = me and a.status in ('accepted', 'in_progress') and a.started_by = 'resident',
      'release', (a.evaluator_id = me or app.person_is_officer_for(me, a.resident_id)) and a.status = 'signed',
      'acknowledge', a.resident_id = me and a.status = 'released',
      'resident_edit', a.resident_id = me and a.status in ('requested', 'returned'),
      'cancel', (a.resident_id = me or app.person_is_officer_for(me, a.resident_id)) and a.status in ('requested', 'accepted', 'returned'),
      'reopen', app.person_is_officer_for(me, a.resident_id) and a.status in ('signed', 'released', 'acknowledged'),
      'reassign', app.person_is_officer_for(me, a.resident_id) and a.status in ('requested', 'accepted', 'declined', 'expired', 'draft', 'in_progress'))
  ) into out;
  return out;
end $$;

create or replace function public.my_notifications(p jsonb default '{}'::jsonb) returns jsonb
language sql stable security invoker set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'kind', n.kind, 'title', n.title, 'link', n.link,
                  'created_at', n.created_at, 'read', n.read_at is not null) order by n.created_at desc), '[]'::jsonb)
  from (select * from app.notifications where person_id = app.me() order by created_at desc limit 50) n
$$;

create or replace function public.mark_notifications_read(p jsonb default '{}'::jsonb) returns jsonb
language sql security definer set search_path = '' as $$
  update app.notifications set read_at = now() where person_id = app.me() and read_at is null;
  select jsonb_build_object('ok', true);
$$;
