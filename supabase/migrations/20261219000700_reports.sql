-- Reference reads and exports. Exports run as security invoker, so a file contains exactly what the same user
-- could see on screen; each file is labelled as an unofficial draft.

create or replace function public.get_template(p jsonb) returns jsonb
language sql stable security invoker set search_path = '' as $$
  select jsonb_build_object('code', tv.template_code, 'version', tv.version, 'review_status', tv.review_status, 'definition', tv.definition)
  from app.template_versions tv where tv.template_code = p->>'code' order by tv.version desc limit 1
$$;

create or replace function public.source_register(p jsonb default '{}'::jsonb) returns jsonb
language sql stable security invoker set search_path = '' as $$
  select coalesce(jsonb_agg(to_jsonb(s) order by s.filename), '[]'::jsonb) from app.source_documents s
$$;

create or replace function public.template_flags(p jsonb) returns jsonb
language sql stable security invoker set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', f.id, 'note', f.note, 'status', f.status, 'resolved_note', f.resolved_note)
                            order by f.status, f.note), '[]'::jsonb)
  from app.template_flags f join app.template_versions tv on tv.id = f.template_version_id
  where tv.template_code = p->>'code'
$$;

-- Resolve a review flag (Training Officer). Publication is refused while any flag of the version is open.
create or replace function public.resolve_template_flag(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me();
begin
  if not app.has_role('training_officer') then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  if length(trim(coalesce(p->>'note', ''))) < 3 then raise exception 'Record how the flag was resolved' using errcode = '22023'; end if;
  update app.template_flags set status = 'resolved', resolved_by = me, resolved_note = p->>'note', resolved_at = now()
   where id = (p->>'id')::uuid and status = 'open';
  if not found then raise exception 'Flag not found or already resolved' using errcode = 'PT404'; end if;
  perform app.log('resolve_flag', 'template_flag', p->>'id');
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.publish_template(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); tv app.template_versions; n int;
begin
  if not app.has_role('training_officer') then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  select * into tv from app.template_versions where template_code = p->>'code' order by version desc limit 1 for update;
  if not found then raise exception 'Template not found' using errcode = 'PT404'; end if;
  if tv.review_status in ('reference_only', 'excluded_patient_identifiers') then
    raise exception 'This source is reference-only and cannot be published as a form' using errcode = 'PT409';
  end if;
  select count(*) into n from app.template_flags where template_version_id = tv.id and status = 'open';
  if n > 0 then raise exception 'Cannot publish: % review flag(s) are still open', n using errcode = 'PT409'; end if;
  update app.template_versions set review_status = 'published', published_at = now(), verified_by = me where id = tv.id;
  update app.source_documents set review_status = 'published' where template_code = tv.template_code;
  perform app.log('publish_template', 'template', tv.template_code, jsonb_build_object('version', tv.version));
  return jsonb_build_object('ok', true, 'version', tv.version);
end $$;

create or replace function app.csv(p text) returns text language sql immutable as $$
  select case when p is null then '' when p ~ '[",\n\r]' or p ~ '^[=+@-]' then '"' || replace(case when p ~ '^[=+@-]' then '''' || p else p end, '"', '""') || '"' else p end
$$;

create or replace function public.export_csv(p jsonb) returns jsonb
language plpgsql security invoker set search_path = '' as $$
declare me uuid := app.require_me(); body text; head text; kind text := p->>'kind';
        allowed boolean := app.is_officer() or app.has_role('training_core') or app.has_role('resident');
begin
  if not allowed then raise exception 'Exports are available to residents (own records), Training Core and Training Officers' using errcode = 'PT403'; end if;
  if kind = 'requirements' then
    head := 'resident_code,resident,year_level,requirement,rule_status,month,due_on,status,exemption_reason';
    select string_agg(concat_ws(',', app.csv(rs.resident_code), app.csv(pe.full_name), app.resident_year_level(q.resident_id)::text,
             app.csv(rr.label), rr.status, 'M' || q.month_no, q.due_on::text, q.status::text, app.csv(q.exemption_reason)),
             E'\n' order by pe.full_name, rr.code, q.month_no, q.slot)
      into body
      from app.requirements q join app.requirement_rules rr on rr.id = q.rule_id
      join app.residents rs on rs.person_id = q.resident_id join app.people pe on pe.id = q.resident_id;
  elsif kind = 'assessments' then
    head := 'request_code,form,resident_code,resident,evaluator,status,evaluation_type,encounter_ref,signed_at_manila,outcome,credited';
    select string_agg(concat_ws(',', a.request_code, app.csv(t.title), app.csv(rs.resident_code), app.csv(pr.full_name), app.csv(pe.full_name),
             a.status::text, coalesce(a.evaluation_type, ''), app.csv(a.encounter_ref),
             coalesce(to_char(a.signed_at at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI'), ''),
             case when a.released_at is not null or a.evaluator_id = me or app.can_oversee(a.resident_id) then coalesce(a.outcome, '') else '' end,
             a.credited::text), E'\n' order by a.created_at)
      into body
      from app.assessments a join app.templates t on t.code = a.template_code join app.residents rs on rs.person_id = a.resident_id
      join app.people pr on pr.id = a.resident_id join app.people pe on pe.id = a.evaluator_id;
  else
    raise exception 'Unknown export' using errcode = '22023';
  end if;
  perform app.log('export', 'csv', kind);
  return jsonb_build_object('filename', 'UNOFFICIAL-DRAFT_' || kind || '_' || to_char(now() at time zone 'Asia/Manila', 'YYYYMMDD-HH24MI') || '.csv',
    'csv', '# UNOFFICIAL DRAFT export from IDH IM Residency Portfolio — not an official PCP document' || E'\n' || head || E'\n' || coalesce(body, ''));
end $$;
