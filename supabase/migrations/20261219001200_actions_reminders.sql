-- Notifications that reach people, reminders that repeat until the work is done, and faster learning-contract logging.
--
--   1. "To do" list per person (app.actions_for): requests to answer, evaluations to finish/sign/release, feedback to
--      acknowledge, corrections, reviews, contract certification and sign-offs, surveys, requirements due soon.
--      It is computed from the records, so it is always right and empties itself when the work is done.
--   2. Event notifications say who and what ("Dr. Ana Dela Cruz requests a Mini-CEX"), and resolve themselves when
--      the item moves on (an answered request no longer counts as unread).
--   3. Reminders: once a day per person and kind, between 07:00 and 20:00 Manila, as long as items stay open past the
--      thresholds in setting `reminder_policy` (proposed — the department confirms). The Training Officer gets a
--      daily digest of requests waiting more than 3 days. Requests past their grace period now really expire.
--   4. Phone/desktop push (Web Push): devices register; an Edge Function sends each new notification within about a
--      minute, outside quiet hours (21:00–07:00). Payloads carry the same short title as the in-app notice — never
--      scores, feedback, notes or patient details.
--   5. Learning contracts: log one case to several rows at once, case codes generated when left blank, certify all
--      pending entries at once, sign-off lines offered only to the right person and in order, certifiers notified.
--   6. Resident progress counts "so far" like the officer grid.

-- JIT compilation costs seconds on these small, many-branch queries (measured: 2.1 s with JIT, 12 ms without).
do $$ begin
  execute format('alter database %I set jit to off', current_database());
end $$;
set jit to off;

-- ================================================================ settings
insert into app.settings (key, value, status, note) values
  ('reminder_policy', $j${"quiet_end": "07:00", "quiet_start": "20:00", "push_quiet_start": "21:00",
     "respond_after_hours": 24, "finish_after_hours": 48, "review_after_hours": 48, "certify_after_hours": 48,
     "acknowledge_after_hours": 24, "correct_after_hours": 24, "due_soon_days": 3, "escalate_after_days": 3}$j$::jsonb,
   'proposed', 'Reminders repeat once a day per kind until the item is done. Times are Manila time. Confirm thresholds and quiet hours.')
on conflict (key) do nothing;
insert into app.settings (key, value, status, note) values
  ('push', '{}'::jsonb, 'confirmed', 'Filled by the deploy: public VAPID key, dispatch URL and subject. The private key lives in Vault.')
on conflict (key) do nothing;

-- ================================================================ helpers
create or replace function app.form_short(p_code text) returns text
language sql immutable set search_path = '' as $$
  select case p_code when 'F05-MINICEX' then 'Mini-CEX' when 'F06-CBD' then 'CbD' when 'F07-DOPS' then 'DOPS'
    when 'F10-OMT' then 'One-Minute Teacher' when 'F03-ORAL' then 'oral exam / OSCE' when 'F04-CONF' then 'conference evaluation'
    when 'F11-REFLECT' then 'reflection paper' when 'F09-SELF' then 'self-assessment' when 'F08-MSF-RES' then 'MSF'
    when 'F18-MSF-FAC' then 'faculty MSF' else coalesce(p_code, 'form') end
$$;

create or replace function app.short_date(p_d date) returns text
language sql stable set search_path = '' as $$ select to_char(p_d, 'FMDD Mon') $$;

-- Secrets: Supabase Vault where it exists; a locked table only on plain Postgres (tests).
create table if not exists app.local_secrets (name text primary key, secret text not null);
alter table app.local_secrets enable row level security;
alter table app.local_secrets force row level security;
revoke all on app.local_secrets from public;

create or replace function app.secret(p_name text) returns text
language plpgsql stable security definer set search_path = '' as $$
declare v text;
begin
  if to_regclass('vault.decrypted_secrets') is not null then
    execute 'select decrypted_secret from vault.decrypted_secrets where name = $1 limit 1' into v using p_name;
  end if;
  if v is null then select secret into v from app.local_secrets where name = p_name; end if;
  return v;
end $$;

-- ================================================================ notifications: content, resolution, dedupe
alter table app.notifications add column if not exists body text;
alter table app.notifications add column if not exists ref text;
alter table app.notifications add column if not exists resolved_at timestamptz;
alter table app.notifications add column if not exists dedupe_key text;
alter table app.notifications add column if not exists push_sent_at timestamptz;
create unique index if not exists notifications_dedupe on app.notifications (dedupe_key) where dedupe_key is not null;
create index if not exists notifications_push_pending on app.notifications (created_at) where push_sent_at is null;
create index if not exists notifications_open_ref on app.notifications (ref) where resolved_at is null;
update app.notifications set push_sent_at = coalesce(push_sent_at, now());   -- history is never pushed

create or replace function app.notify_once(p_person uuid, p_kind text, p_title text, p_body text, p_link text,
                                           p_ref text, p_dedupe text) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if p_person is null then return false; end if;
  insert into app.notifications (person_id, kind, title, body, link, ref, dedupe_key)
  values (p_person, p_kind, left(p_title, 200), left(p_body, 300), p_link, p_ref, p_dedupe)
  on conflict (dedupe_key) where dedupe_key is not null do nothing;
  return found;
end $$;

-- Event notices from the workflow get names and the form: "Dr. Ana Dela Cruz requests a Mini-CEX".
create or replace function app.enrich_notification() returns trigger
language plpgsql security definer set search_path = '' as $$
declare a app.assessments; res text; ev text; f text;
begin
  if new.ref is null and new.link ~ '^#/(evaluate|item)/[0-9a-f-]{36}$' then
    select * into a from app.assessments where id = substring(new.link from '[0-9a-f-]{36}$')::uuid;
    if found then
      new.ref := 'assessment:' || a.id;
      res := (select full_name from app.people where id = a.resident_id);
      ev := (select full_name from app.people where id = a.evaluator_id);
      f := app.form_short(a.template_code);
      new.title := case new.kind
        when 'request' then res || ' requests a ' || f
        when 'accepted' then ev || ' accepted your ' || f || ' request'
        when 'declined' then ev || ' declined your ' || f || ' request'
        when 'returned' then ev || ' returned your ' || f || ' request for a correction'
        when 'released' then 'Feedback ready: ' || f || ' from ' || ev
        when 'resubmitted' then res || ' corrected the ' || f || ' request'
        when 'reopened' then 'The ' || f || ' for ' || res || ' was reopened for correction'
        else new.title end;
      new.body := coalesce(new.body, a.request_code || coalesce(' · due ' || app.short_date(a.due_on), '') || ' · ' ||
        case new.kind when 'request' then 'Tap to accept or decline.' when 'released' then 'Read it and acknowledge receipt.'
          when 'returned' then 'Correct it and send it back.' when 'declined' then 'Choose another evaluator.'
          when 'resubmitted' then 'Continue the evaluation.' else 'Tap to open.' end);
    end if;
  elsif new.ref is null and new.link ~ '^#/review/[0-9a-f-]{36}$' then
    new.ref := 'submission:' || substring(new.link from '[0-9a-f-]{36}$');
    new.title := coalesce((select pe.full_name || ' submitted a ' || app.form_short(s.template_code) || ' for your review'
                           from app.resident_submissions s join app.people pe on pe.id = s.resident_id
                           where s.id = substring(new.link from '[0-9a-f-]{36}$')::uuid), new.title);
  end if;
  return new;
end $$;
drop trigger if exists enrich on app.notifications;
create trigger enrich before insert on app.notifications for each row execute function app.enrich_notification();

-- A notice stops counting as unread once the thing it asked for has happened.
create or replace function app.resolve_assessment_notices() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.status is distinct from old.status then
    update app.notifications set resolved_at = now(), read_at = coalesce(read_at, now())
     where ref = 'assessment:' || new.id and resolved_at is null
       and ((kind in ('request', 'resubmitted') and new.status not in ('requested'))
         or (kind = 'released' and new.status = 'acknowledged')
         or (kind = 'returned' and new.status <> 'returned')
         or (kind in ('accepted', 'reopened') and new.status in ('signed', 'released', 'acknowledged', 'cancelled', 'expired'))
         or (new.status in ('cancelled', 'expired')));
  end if;
  return null;
end $$;
drop trigger if exists resolve_notices on app.assessments;
create trigger resolve_notices after update of status on app.assessments for each row execute function app.resolve_assessment_notices();

create or replace function app.resolve_submission_notices() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.status is distinct from old.status and new.status <> 'submitted' then
    update app.notifications set resolved_at = now(), read_at = coalesce(read_at, now())
     where ref = 'submission:' || new.id and resolved_at is null;
  end if;
  return null;
end $$;
drop trigger if exists resolve_notices on app.resident_submissions;
create trigger resolve_notices after update of status on app.resident_submissions for each row execute function app.resolve_submission_notices();

-- ================================================================ contract helpers
-- Who may sign a contract line (same rule as sign_contract): 1 resident, 2 an evaluator for the rotation,
-- 3+ the section head of the rotation's section, the chair or the Training Officer.
create or replace function app.contract_slot_ok(p_person uuid, p_contract uuid, p_slot int) returns boolean
language sql stable security definer set search_path = '' as $$
  select case p_slot
    when 1 then p_person = c.resident_id
    when 2 then app.person_can_evaluate(p_person, c.resident_id, least(ra.ends_on, greatest(ra.starts_on, current_date)))
    else p_person <> c.resident_id and (
      exists (select 1 from app.role_assignments r join app.rotation_areas ar on ar.code = ra.area_code
              where r.person_id = p_person and r.role = 'section_head' and r.revoked_at is null and r.section is not distinct from ar.section)
      or app.person_has_role(p_person, 'chair') or app.person_has_role(p_person, 'training_officer')) end
  from app.contracts c join app.rotation_assignments ra on ra.id = c.rotation_id where c.id = p_contract
$$;

-- Lines still to sign in the stage that is open now: initial while the contract is open; final once the initial
-- discussion is complete and the rotation is in its last week (or over).
create or replace function app.contract_open_lines(p_contract uuid) returns table (stage text, slot int, label text)
language sql stable security definer set search_path = '' as $$
  select s.value->>'stage', (l.n)::int, l.label
  from app.contracts c join app.rotation_assignments ra on ra.id = c.rotation_id
  join app.template_versions tv on tv.id = c.template_version_id
  cross join lateral jsonb_array_elements(tv.definition->'signoffs') s
  cross join lateral jsonb_array_elements_text(s.value->'signers') with ordinality l(label, n)
  where c.id = p_contract
    and ((s.value->>'stage' = 'initial' and c.status = 'open')
      or (s.value->>'stage' = 'final' and c.status = 'initial_signed' and current_date >= ra.ends_on - 7))
    and not exists (select 1 from app.contract_signoffs x where x.contract_id = c.id and x.stage = s.value->>'stage' and x.signer_slot = l.n)
$$;

-- People who can certify a contract's entries today: the named rotation supervisor and assigned evaluators.
create or replace function app.contract_certifiers(p_contract uuid) returns uuid[]
language sql stable security definer set search_path = '' as $$
  select coalesce(array_agg(distinct x.pid), '{}') from (
    select ra.supervisor_id pid, c.resident_id res, least(ra.ends_on, greatest(ra.starts_on, current_date)) d
    from app.contracts c join app.rotation_assignments ra on ra.id = c.rotation_id where c.id = p_contract
    union
    select s.supervisor_id, c.resident_id, least(ra.ends_on, greatest(ra.starts_on, current_date))
    from app.contracts c join app.rotation_assignments ra on ra.id = c.rotation_id
    join app.supervision s on s.relation = 'evaluator' and s.revoked_at is null
      and least(ra.ends_on, greatest(ra.starts_on, current_date)) between s.starts_on and s.ends_on
      and (s.resident_id = c.resident_id or (s.resident_id is null and s.area_code = ra.area_code))
    where c.id = p_contract) x
  where x.pid is not null and app.person_can_evaluate(x.pid, x.res, x.d)
$$;

-- ================================================================ the to-do list
create or replace function app.actions_for(p_person uuid) returns jsonb
language sql stable security definer set search_path = '' set jit = off as $$
  with items as (
    -- evaluator: answer requests
    select 'respond' kind, 'evaluator' role, rp.full_name || ' requests a ' || app.form_short(a.template_code) title,
           a.request_code || coalesce(' · due ' || app.short_date(a.due_on), '') || ' · accept or decline' detail,
           '#/evaluate/' || a.id link, a.created_at since, a.due_on
    from app.assessments a join app.people rp on rp.id = a.resident_id
    where a.evaluator_id = p_person and a.status = 'requested'
    union all
    -- evaluator: finish and sign (accepted, saved scores, or "Evaluate now" drafts)
    select 'finish', 'evaluator', 'Finish and sign the ' || app.form_short(a.template_code) || ' for ' || rp.full_name,
           a.request_code || case when a.status = 'draft' then ' · started by you' else '' end, '#/evaluate/' || a.id, a.updated_at, a.due_on
    from app.assessments a join app.people rp on rp.id = a.resident_id
    where a.evaluator_id = p_person and (a.status in ('accepted', 'in_progress') or (a.status = 'draft' and a.started_by = 'evaluator'))
    union all
    -- evaluator: release (when the release policy is manual)
    select 'release', 'evaluator', 'Release the signed ' || app.form_short(a.template_code) || ' to ' || rp.full_name,
           a.request_code, '#/evaluate/' || a.id, a.signed_at, null
    from app.assessments a join app.people rp on rp.id = a.resident_id
    where a.evaluator_id = p_person and a.status = 'signed'
    union all
    -- reviewer: submissions
    select 'review', 'reviewer', 'Review ' || rp.full_name || '''s ' || app.form_short(s.template_code),
           coalesce(nullif(s.title, ''), 'Submitted ' || app.short_date((s.submitted_at at time zone 'Asia/Manila')::date)),
           '#/review/' || s.id, s.submitted_at, null
    from app.resident_submissions s join app.people rp on rp.id = s.resident_id
    where s.reviewer_id = p_person and s.status = 'submitted'
    union all
    -- certifier: logged cases waiting
    select 'certify', 'evaluator', 'Certify ' || count(*) || ' logged case' || case when count(*) > 1 then 's' else '' end || ' for ' || rp.full_name,
           ar.name || ' learning contract', '#/contract/' || c.id, min(e.logged_at), null
    from app.contracts c join app.rotation_assignments ra on ra.id = c.rotation_id
    join app.rotation_areas ar on ar.code = ra.area_code join app.people rp on rp.id = c.resident_id
    join app.contract_entries e on e.contract_id = c.id and e.mark = 'encountered' and e.certified_by is null
    where c.status <> 'final_signed' and c.resident_id <> p_person
      and app.person_can_evaluate(p_person, c.resident_id, least(ra.ends_on, greatest(ra.starts_on, current_date)))
    group by c.id, rp.full_name, ar.name
    union all
    -- contract sign-off lines waiting for this person (the resident first, then the evaluator, then the section head)
    select 'signoff', case when l.slot = 1 then 'resident' else 'evaluator' end,
           'Sign the ' || l.stage || ' learning-contract discussion' || case when l.slot = 1 then '' else ' for ' || rp.full_name end,
           ar.name || ' · as ' || l.label, '#/contract/' || c.id,
           case l.stage when 'initial' then ra.starts_on else ra.ends_on - 7 end::timestamptz, case l.stage when 'final' then ra.ends_on end
    from app.contracts c join app.rotation_assignments ra on ra.id = c.rotation_id
    join app.rotation_areas ar on ar.code = ra.area_code join app.people rp on rp.id = c.resident_id
    cross join lateral app.contract_open_lines(c.id) l
    where app.contract_slot_ok(p_person, c.id, l.slot)
      and not exists (select 1 from app.contract_open_lines(c.id) e where e.stage = l.stage and e.slot < l.slot and e.slot <= 2)
    union all
    -- feedback surveys to answer
    select 'survey', 'respondent', 'Answer the feedback survey about ' || sp.full_name, mc.period_label || ' · closes ' || app.short_date(mc.closes_on),
           '#/survey?i=' || i.id, i.invited_at, mc.closes_on
    from app.msf_invitations i join app.msf_campaigns mc on mc.id = i.campaign_id join app.people sp on sp.id = mc.subject_id
    where i.respondent_id = p_person and i.status = 'pending' and mc.status = 'open' and mc.closes_on >= current_date
    union all
    -- resident: acknowledge released feedback
    select 'acknowledge', 'resident', 'Read and acknowledge your ' || app.form_short(a.template_code) || ' feedback',
           'From ' || ev.full_name || ' · ' || a.request_code, '#/item/' || a.id, a.released_at, null
    from app.assessments a join app.people ev on ev.id = a.evaluator_id
    where a.resident_id = p_person and a.status = 'released'
    union all
    -- resident: correct a returned request
    select 'correct', 'resident', 'Correct and resend your ' || app.form_short(a.template_code) || ' request',
           'Returned by ' || ev.full_name || ' · ' || a.request_code, '#/item/' || a.id, a.updated_at, a.due_on
    from app.assessments a join app.people ev on ev.id = a.evaluator_id
    where a.resident_id = p_person and a.status = 'returned'
    union all
    -- resident: declined or expired request with nothing newer for the same requirement
    select 'reselect', 'resident', 'Ask another evaluator for your ' || app.form_short(a.template_code),
           case a.status when 'declined' then 'Declined by ' else 'No answer from ' end || ev.full_name || ' · ' || a.request_code,
           '#/item/' || a.id, a.updated_at, a.due_on
    from app.assessments a join app.people ev on ev.id = a.evaluator_id
    where a.resident_id = p_person and a.status in ('declined', 'expired') and a.updated_at > now() - interval '30 days'
      and not exists (select 1 from app.assessments b where b.resident_id = a.resident_id and b.id <> a.id and b.created_at > a.created_at
                      and b.template_code = a.template_code and b.requirement_id is not distinct from a.requirement_id)
    union all
    -- resident: revise a returned submission / read reviewed feedback
    select case s.status when 'returned' then 'revise' else 'read_review' end, 'resident',
           case s.status when 'returned' then 'Revise your ' else 'Read the review of your ' end || app.form_short(s.template_code),
           coalesce(nullif(s.title, ''), ''), '#/r/log?open=' || s.id, coalesce(s.reviewed_at, s.updated_at), null
    from app.resident_submissions s
    where s.resident_id = p_person and (s.status = 'returned' or (s.status = 'reviewed' and s.acknowledged_at is null))
    union all
    -- resident: requirements due within a week (or late) with nothing started
    select 'due', 'resident',
           case when rr.activity in ('reflection', 'self_assessment') then 'Write your ' else 'Request your ' end || rr.label || ' for M' || q.month_no,
           case when q.due_on < current_date then 'Overdue since ' else 'Due ' end || app.short_date(q.due_on),
           case when rr.activity in ('reflection', 'self_assessment') then '#/r/log?req=' || q.id else '#/r/request?req=' || q.id end,
           q.period_start::timestamptz, q.due_on
    from app.requirements q join app.requirement_rules rr on rr.id = q.rule_id
    where q.resident_id = p_person and q.status = 'open' and q.period_start <= current_date and q.due_on <= current_date + 7
      and rr.activity in ('minicex', 'cbd', 'omt', 'dops', 'reflection', 'self_assessment')
      and not exists (select 1 from app.assessments a where a.requirement_id = q.id
                      and a.status not in ('declined', 'expired', 'cancelled'))
      and not exists (select 1 from app.resident_submissions s where s.requirement_id = q.id and s.status in ('submitted', 'reviewed'))
    union all
    -- Training Officer: requests to reassign
    select 'reassign', 'officer', 'Reassign ' || count(*) || ' declined or expired request' || case when count(*) > 1 then 's' else '' end,
           'Residents are waiting for an evaluator', '#/o/dept', min(a.updated_at), null
    from app.assessments a
    where app.person_has_role(p_person, 'training_officer') and a.status in ('declined', 'expired') and a.updated_at > now() - interval '60 days'
      and not exists (select 1 from app.assessments b where b.resident_id = a.resident_id and b.id <> a.id and b.created_at > a.created_at
                      and b.template_code = a.template_code and b.requirement_id is not distinct from a.requirement_id)
    having count(*) > 0
  )
  select coalesce(jsonb_agg(jsonb_build_object('kind', kind, 'role', role, 'title', title, 'detail', detail, 'link', link,
           'since', since, 'due_on', due_on,
           'urgency', case when due_on < current_date then 'overdue' when due_on <= current_date + 2 then 'soon'
                           when since < now() - interval '3 days' then 'waiting' else 'normal' end)
         order by case when due_on < current_date then 0 when due_on <= current_date + 2 then 1
                       when since < now() - interval '3 days' then 2 else 3 end, since), '[]'::jsonb)
  from items
$$;

create or replace function public.my_actions(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql stable security definer set search_path = '' set jit = off as $$
declare me uuid := app.require_me(); items jsonb := app.actions_for(me);
begin
  return jsonb_build_object('items', items, 'count', jsonb_array_length(items),
    'unread', (select count(*) from app.notifications where person_id = me and read_at is null and resolved_at is null));
end $$;

create or replace function public.my_notifications(p jsonb default '{}'::jsonb) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'kind', n.kind, 'title', n.title, 'body', n.body, 'link', n.link,
           'created_at', n.created_at, 'read', n.read_at is not null, 'resolved', n.resolved_at is not null) order by n.created_at desc), '[]'::jsonb)
  from (select * from app.notifications where person_id = app.me() order by created_at desc limit 50) n
$$;

create or replace function public.mark_notifications_read(p jsonb default '{}'::jsonb) returns jsonb
language sql security definer set search_path = '' as $$
  with x as (update app.notifications set read_at = now()
             where person_id = app.me() and read_at is null
               and (p->'ids' is null or id in (select (jsonb_array_elements_text(p->'ids'))::bigint)) returning 1)
  select jsonb_build_object('marked', (select count(*) from x))
$$;

-- ================================================================ reminders
create or replace function app.run_reminders(p_at timestamptz default now()) returns jsonb
language plpgsql security definer set search_path = '' set jit = off as $$
declare pol jsonb := coalesce(app.setting('reminder_policy'), '{}'::jsonb);
        lt time := (p_at at time zone 'Asia/Manila')::time; d date := (p_at at time zone 'Asia/Manila')::date;
        made int := 0; r record; esc int;
begin
  if lt < coalesce(pol->>'quiet_end', '07:00')::time or lt >= coalesce(pol->>'quiet_start', '20:00')::time then
    return jsonb_build_object('created', 0, 'skipped', 'quiet hours');
  end if;
  for r in
    with people as (select pe.id from app.people pe where pe.active and pe.user_id is not null),
    due as (
      select pe.id person_id, x.value a from people pe cross join lateral jsonb_array_elements(app.actions_for(pe.id)) x),
    picked as (
      select person_id, a->>'kind' kind, a->>'title' title, (a->>'since')::timestamptz since, (a->>'due_on')::date due_on
      from due
      where case a->>'kind'
        when 'respond' then (a->>'since')::timestamptz < p_at - make_interval(hours => coalesce((pol->>'respond_after_hours')::int, 24))
                            or (a->>'due_on')::date <= d + 1
        when 'finish' then (a->>'since')::timestamptz < p_at - make_interval(hours => coalesce((pol->>'finish_after_hours')::int, 48))
        when 'release' then (a->>'since')::timestamptz < p_at - interval '24 hours'
        when 'review' then (a->>'since')::timestamptz < p_at - make_interval(hours => coalesce((pol->>'review_after_hours')::int, 48))
        when 'certify' then (a->>'since')::timestamptz < p_at - make_interval(hours => coalesce((pol->>'certify_after_hours')::int, 48))
        when 'acknowledge' then (a->>'since')::timestamptz < p_at - make_interval(hours => coalesce((pol->>'acknowledge_after_hours')::int, 24))
        when 'correct' then (a->>'since')::timestamptz < p_at - make_interval(hours => coalesce((pol->>'correct_after_hours')::int, 24))
        when 'reselect' then (a->>'since')::timestamptz < p_at - interval '24 hours'
        when 'revise' then (a->>'since')::timestamptz < p_at - interval '24 hours'
        when 'due' then (a->>'due_on')::date <= d + coalesce((pol->>'due_soon_days')::int, 3)
        when 'survey' then (a->>'due_on')::date <= d + 3 or (a->>'since')::timestamptz < p_at - interval '3 days'
        when 'signoff' then (a->>'since')::timestamptz < p_at - interval '24 hours'
        else false end)
    select person_id, kind, count(*) n, min(since) oldest, min(due_on) first_due, (array_agg(title order by since))[1] first_title
    from picked group by person_id, kind
  loop
    if app.notify_once(r.person_id, 'reminder',
         case when r.n = 1 then 'Reminder: ' || r.first_title
              else 'Reminder: ' || r.n || ' ' || case r.kind
                when 'respond' then 'evaluation requests are waiting for your answer'
                when 'finish' then 'evaluations to finish and sign'
                when 'release' then 'signed evaluations to release'
                when 'review' then 'submissions to review'
                when 'certify' then 'learning contracts have cases to certify'
                when 'acknowledge' then 'feedback items to read and acknowledge'
                when 'correct' then 'requests need your correction'
                when 'reselect' then 'requests need another evaluator'
                when 'revise' then 'submissions to revise or read'
                when 'due' then 'requirements are due soon'
                when 'survey' then 'feedback surveys to answer'
                when 'signoff' then 'learning-contract sign-offs are waiting'
                else 'items need you' end end,
         'Waiting since ' || app.short_date((r.oldest at time zone 'Asia/Manila')::date)
           || coalesce(' · first due ' || app.short_date(r.first_due), '') || '. Open the app to see the list.',
         case when r.kind in ('respond', 'finish', 'release', 'review', 'certify') then '#/e/queue' else '#/todo' end,
         'remind:' || r.kind, 'remind:' || r.kind || ':' || r.person_id || ':' || d) then
      made := made + 1;
    end if;
  end loop;

  -- Training Officer digest: requests that have waited too long
  select count(*) into esc from app.assessments a
   where a.status = 'requested' and a.created_at < p_at - make_interval(days => coalesce((pol->>'escalate_after_days')::int, 3));
  if esc > 0 then
    for r in select distinct ra.person_id from app.role_assignments ra join app.people pe on pe.id = ra.person_id
             where ra.role = 'training_officer' and ra.revoked_at is null and pe.active loop
      if app.notify_once(r.person_id, 'escalation',
           esc || ' evaluation request' || case when esc > 1 then 's have' else ' has' end || ' waited more than '
             || coalesce((pol->>'escalate_after_days')::int, 3) || ' days',
           'See the evaluator workload on the Department screen.', '#/o/dept', 'remind:escalation',
           'remind:escalation:' || r.person_id || ':' || d) then made := made + 1; end if;
    end loop;
  end if;

  -- Reminders whose items are all done stop counting as unread.
  update app.notifications n set resolved_at = p_at, read_at = coalesce(n.read_at, p_at)
   where n.kind = 'reminder' and n.resolved_at is null
     and not exists (select 1 from jsonb_array_elements(app.actions_for(n.person_id)) x where 'remind:' || (x->>'kind') = n.ref);
  return jsonb_build_object('created', made);
end $$;

-- Requests past their due date by more than the grace period expire (the cron job runs this every night).
create or replace function app.expire_requests() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare n int; r record;
begin
  n := 0;
  for r in
    update app.assessments set status = 'expired', row_version = row_version + 1, updated_at = now()
     where status = 'requested'
       and due_on < current_date - coalesce((app.setting('request_expiry')->>'days_after_due')::int, 14)
    returning id, resident_id, template_code, request_code
  loop
    insert into app.assessment_events (assessment_id, actor_id, action, from_status, to_status) values (r.id, null, 'expired', 'requested', 'expired');
    perform app.notify(r.resident_id, 'expired', 'Your ' || app.form_short(r.template_code) || ' request ' || r.request_code
                       || ' expired without an answer — ask another evaluator', '#/item/' || r.id);
    n := n + 1;
  end loop;
  return jsonb_build_object('expired', n);
end $$;

-- ================================================================ push (Web Push)
create table if not exists app.push_subscriptions (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null references app.people (id),
  endpoint text not null unique check (endpoint ~ '^https://' and length(endpoint) <= 1000),
  p256dh text not null check (length(p256dh) between 60 and 120),
  auth text not null check (length(auth) between 16 and 40),
  user_agent text,
  created_at timestamptz not null default now(),
  last_ok_at timestamptz,
  failures int not null default 0,
  disabled_at timestamptz
);
create index if not exists push_subscriptions_person on app.push_subscriptions (person_id) where disabled_at is null;
alter table app.push_subscriptions enable row level security;
alter table app.push_subscriptions force row level security;
drop policy if exists own on app.push_subscriptions;
create policy own on app.push_subscriptions for select to authenticated using (person_id = (select app.me()));
revoke all on app.push_subscriptions from anon, authenticated;

create or replace function public.push_config(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare me uuid := app.require_me(); k text := app.setting('push')->>'public_key';
begin
  return jsonb_build_object('enabled', k is not null, 'public_key', k,
    'devices', (select count(*) from app.push_subscriptions where person_id = me and disabled_at is null));
end $$;

create or replace function public.save_push_subscription(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); sid uuid;
begin
  if p->>'endpoint' is null or p#>>'{keys,p256dh}' is null or p#>>'{keys,auth}' is null then
    raise exception 'Incomplete subscription' using errcode = '22023';
  end if;
  insert into app.push_subscriptions (person_id, endpoint, p256dh, auth, user_agent)
  values (me, p->>'endpoint', p#>>'{keys,p256dh}', p#>>'{keys,auth}', left(p->>'user_agent', 300))
  on conflict (endpoint) do update set person_id = excluded.person_id, p256dh = excluded.p256dh, auth = excluded.auth,
     user_agent = excluded.user_agent, disabled_at = null, failures = 0
  returning id into sid;
  return jsonb_build_object('id', sid);
end $$;

create or replace function public.delete_push_subscription(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me();
begin
  delete from app.push_subscriptions where person_id = me and endpoint = p->>'endpoint';
  return jsonb_build_object('ok', true);
end $$;

-- A test notice to check the phone receives alerts (at most one a minute).
create or replace function public.push_test(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me();
begin
  perform app.notify_once(me, 'test', 'Alerts are working on this device', 'You will get evaluation requests and reminders here.',
                          '#/todo', null, 'test:' || me || ':' || to_char(now(), 'YYYYMMDDHH24MI'));
  return jsonb_build_object('ok', true);
end $$;

-- For the push-dispatch Edge Function only (service role + shared secret): claim pending notices with their devices.
create or replace function public.push_claim(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' set jit = off as $$
declare pol jsonb := coalesce(app.setting('reminder_policy'), '{}'::jsonb); lt time := (now() at time zone 'Asia/Manila')::time;
        out jsonb; cfg jsonb := coalesce(app.setting('push'), '{}'::jsonb);
begin
  if coalesce(p->>'secret', '') = '' or p->>'secret' is distinct from app.secret('portfolio_dispatch_secret') then
    raise exception 'Not allowed' using errcode = 'PT403';
  end if;
  -- nothing to send: no active device, already resolved, or too old to be useful
  update app.notifications n set push_sent_at = now()
   where n.push_sent_at is null
     and (n.resolved_at is not null or n.created_at < now() - interval '1 day'
          or not exists (select 1 from app.push_subscriptions s where s.person_id = n.person_id and s.disabled_at is null));
  if lt < coalesce(pol->>'quiet_end', '07:00')::time or lt >= coalesce(pol->>'push_quiet_start', '21:00')::time then
    return jsonb_build_object('messages', '[]'::jsonb, 'quiet', true);
  end if;
  with claimed as (
    update app.notifications n set push_sent_at = now()
     where n.id in (select id from app.notifications where push_sent_at is null order by created_at
                    limit greatest(1, least(coalesce((p->>'limit')::int, 100), 500)) for update skip locked)
    returning n.*)
  select coalesce(jsonb_agg(jsonb_build_object('notification_id', c.id, 'subscription_id', s.id, 'endpoint', s.endpoint,
           'p256dh', s.p256dh, 'auth', s.auth,
           'payload', jsonb_build_object('title', c.title, 'body', coalesce(c.body, ''), 'url', coalesce(c.link, '#/todo'),
                                         'tag', 'n' || c.id, 'badge', jsonb_array_length(app.actions_for(c.person_id))))), '[]'::jsonb)
    into out
  from claimed c join app.push_subscriptions s on s.person_id = c.person_id and s.disabled_at is null;
  return jsonb_build_object('messages', out, 'vapid', jsonb_build_object('public_key', cfg->>'public_key',
           'private_key', app.secret('portfolio_vapid_private'), 'subject', coalesce(cfg->>'subject', 'mailto:noreply@example.invalid')));
end $$;

create or replace function public.push_report(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if coalesce(p->>'secret', '') = '' or p->>'secret' is distinct from app.secret('portfolio_dispatch_secret') then
    raise exception 'Not allowed' using errcode = 'PT403';
  end if;
  update app.push_subscriptions s set last_ok_at = now(), failures = 0
   where s.id in (select (x->>'subscription_id')::uuid from jsonb_array_elements(p->'results') x where (x->>'status')::int between 200 and 299);
  update app.push_subscriptions s set disabled_at = now()
   where s.id in (select (x->>'subscription_id')::uuid from jsonb_array_elements(p->'results') x where (x->>'status')::int in (403, 404, 410));
  update app.push_subscriptions s set failures = failures + 1, disabled_at = case when failures + 1 >= 5 then now() end
   where s.id in (select (x->>'subscription_id')::uuid from jsonb_array_elements(p->'results') x
                  where (x->>'status')::int not between 200 and 299 and (x->>'status')::int not in (403, 404, 410));
  return jsonb_build_object('ok', true);
end $$;

-- Wake the Edge Function (pg_net, after commit) when there is something to push. Never blocks a write.
create or replace function app.kick_push() returns void
language plpgsql security definer set search_path = '' as $$
declare url text := app.setting('push')->>'dispatch_url'; sec text;
begin
  if url is null or to_regprocedure('net.http_post(text,jsonb,jsonb,jsonb,integer)') is null then return; end if;
  if not exists (select 1 from app.notifications where push_sent_at is null and created_at > now() - interval '1 day') then return; end if;
  sec := app.secret('portfolio_dispatch_secret');
  if sec is null then return; end if;
  execute 'select net.http_post(url := $1, body := ''{}''::jsonb, params := ''{}''::jsonb, headers := $2, timeout_milliseconds := 10000)'
    using url, jsonb_build_object('Content-Type', 'application/json', 'x-dispatch-secret', sec);
exception when others then
  null;
end $$;

create or replace function app.kick_push_trigger() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform app.kick_push();
  return null;
end $$;
drop trigger if exists kick_push on app.notifications;
create trigger kick_push after insert on app.notifications for each statement execute function app.kick_push_trigger();

-- ================================================================ learning contracts: faster logging
-- Log one case to one or more rows. A blank case code gets the next code for the day (C261219-01, C261219-02 …);
-- the same code is used on every row ticked (one patient can count for several topics). Rows that already have
-- that case are skipped, not refused.
create or replace function public.log_contract_entries(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); c app.contracts; def jsonb; m app.contract_mark := coalesce(p->>'mark', 'encountered')::app.contract_mark;
        ref text := nullif(trim(p->>'encounter_ref'), ''); d date := coalesce((p->>'encounter_date')::date, current_date);
        k text; ids uuid[] := '{}'; eid uuid; skipped int := 0; prefix text; seq int; sup uuid; area text;
begin
  select * into c from app.contracts where id = (p->>'contract_id')::uuid for update;
  if not found or c.resident_id <> me then raise exception 'Not allowed' using errcode = 'PT403'; end if;
  if c.status = 'final_signed' then raise exception 'The contract is completed and locked' using errcode = 'PT409'; end if;
  if jsonb_typeof(p->'row_keys') <> 'array' or jsonb_array_length(p->'row_keys') = 0 then
    raise exception 'Choose at least one row' using errcode = '22023';
  end if;
  if jsonb_array_length(p->'row_keys') > 30 then raise exception 'Up to 30 rows at a time' using errcode = '22023'; end if;
  if d > current_date then raise exception 'The date cannot be in the future' using errcode = '22023'; end if;
  select definition into def from app.template_versions where id = c.template_version_id;
  if exists (select 1 from jsonb_array_elements_text(p->'row_keys') rk
             where not exists (select 1 from jsonb_array_elements(def->'blocks') b, jsonb_array_elements(b.value->'rows') r
                               where b.value->>'type' = 'case_table' and r.value->>'key' = rk and r.value->>'kind' = 'item')) then
    raise exception 'Unknown row' using errcode = '22023';
  end if;
  if m = 'encountered' and ref is null then
    prefix := 'C' || to_char(d, 'YYMMDD') || '-';
    select coalesce(max(substring(e.encounter_ref from length(prefix) + 1)::int), 0) + 1 into seq
      from app.contract_entries e join app.contracts c2 on c2.id = e.contract_id
     where c2.resident_id = me and e.encounter_ref ~ ('^' || prefix || '[0-9]{2,3}$');
    ref := prefix || lpad(seq::text, 2, '0');
  end if;
  if m <> 'encountered' then ref := null; end if;
  if ref is not null and ref !~ '^[A-Za-z0-9][A-Za-z0-9._-]{1,39}$' then
    raise exception 'Use letters, numbers, dot, dash or underscore for the case code (no names or chart numbers)' using errcode = '22023';
  end if;
  for k in select distinct value from jsonb_array_elements_text(p->'row_keys') loop
    insert into app.contract_entries (contract_id, row_key, mark, encounter_ref, encounter_date, logged_by)
    values (c.id, k, m, ref, case when m = 'encountered' then d end, me)
    on conflict do nothing
    returning id into eid;
    if eid is null then skipped := skipped + 1; else ids := ids || eid; end if;
    eid := null;
  end loop;
  if m = 'encountered' and cardinality(ids) > 0 then
    select ar.name into area from app.rotation_assignments ra join app.rotation_areas ar on ar.code = ra.area_code where ra.id = c.rotation_id;
    foreach sup in array app.contract_certifiers(c.id) loop
      perform app.notify_once(sup, 'contract', (select full_name from app.people where id = me) || ' logged cases in the ' || area || ' learning contract',
                              'Certify them when you can.', '#/contract/' || c.id, 'contract:' || c.id,
                              'contract-logged:' || c.id || ':' || sup || ':' || current_date);
    end loop;
  end if;
  return jsonb_build_object('logged', cardinality(ids), 'skipped', skipped, 'ids', to_jsonb(ids), 'encounter_ref', ref);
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
  if c.status = 'final_signed' then raise exception 'The contract is completed and locked' using errcode = 'PT409'; end if;
  update app.contract_entries set certified_by = me, certified_at = now()
   where contract_id = c.id and mark = 'encountered' and certified_by is null
     and (coalesce((p->>'all')::boolean, false)
          or id in (select (jsonb_array_elements_text(coalesce(p->'entry_ids', '[]'::jsonb)))::uuid));
  get diagnostics n = row_count;
  perform app.log('certify_contract', 'contract', c.id::text, jsonb_build_object('entries', n));
  if n > 0 then
    perform app.notify_once(c.resident_id, 'contract', (select full_name from app.people where id = me) || ' certified ' || n
                            || ' case' || case when n > 1 then 's' else '' end || ' in your learning contract', null,
                            '#/contract/' || c.id, 'contract:' || c.id, 'contract-certified:' || c.id || ':' || now());
  end if;
  return jsonb_build_object('certified', n);
end $$;

create or replace function public.sign_contract(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); c app.contracts; def jsonb; v_stage text := p->>'stage'; v_slot int := (p->>'slot')::int;
        lbl text; nxt record; total int;
begin
  select * into c from app.contracts where id = (p->>'contract_id')::uuid for update;
  if not found then raise exception 'Not found' using errcode = 'PT404'; end if;
  select definition into def from app.template_versions where id = c.template_version_id;
  select s.value->'signers'->>(v_slot - 1) into lbl from jsonb_array_elements(def->'signoffs') s where s.value->>'stage' = v_stage;
  if lbl is null then raise exception 'No such signature line' using errcode = '22023'; end if;
  if v_stage = 'final' and c.status <> 'initial_signed' then
    raise exception 'Sign the initial discussion (start of rotation) first; the final discussion comes at the end' using errcode = 'PT409';
  end if;
  if v_stage = 'initial' and c.status <> 'open' then raise exception 'The initial sign-off is already complete' using errcode = 'PT409'; end if;
  if not app.contract_slot_ok(me, c.id, v_slot) then raise exception 'You are not the signatory for "%"', lbl using errcode = 'PT403'; end if;
  insert into app.contract_signoffs (contract_id, stage, signer_slot, signer_label, person_id, discussed_on)
  values (c.id, v_stage, v_slot, lbl, me, coalesce((p->>'discussed_on')::date, current_date))
  on conflict (contract_id, stage, signer_slot) do nothing;
  if not found then raise exception 'That line is already signed' using errcode = 'PT409'; end if;
  total := jsonb_array_length((select s.value->'signers' from jsonb_array_elements(def->'signoffs') s where s.value->>'stage' = v_stage));
  if (select count(*) from app.contract_signoffs where contract_id = c.id and stage = v_stage) >= total then
    update app.contracts set status = case v_stage when 'initial' then 'initial_signed' else 'final_signed' end where id = c.id;
  else
    -- tell the next signatory
    select l.slot, l.label into nxt from app.contract_open_lines(c.id) l where l.stage = v_stage order by l.slot limit 1;
    if found then
      if nxt.slot = 1 then
        perform app.notify_once(c.resident_id, 'contract', 'Sign your ' || v_stage || ' learning-contract discussion', null,
                                '#/contract/' || c.id, 'contract:' || c.id, 'contract-sign:' || c.id || ':' || v_stage || ':1');
      elsif nxt.slot = 2 then
        perform app.notify_once(x, 'contract', (select full_name from app.people where id = c.resident_id) || ' is waiting for your '
                                || v_stage || ' learning-contract signature', 'Sign as ' || nxt.label || '.', '#/contract/' || c.id,
                                'contract:' || c.id, 'contract-sign:' || c.id || ':' || v_stage || ':2:' || x)
          from unnest(app.contract_certifiers(c.id)) x;
      end if;
    end if;
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- Contract view: adds progress, which lines this person can sign now, and the next suggested case code.
create or replace function public.get_contract(p jsonb) returns jsonb
language plpgsql stable security invoker set search_path = '' as $$
declare c app.contracts; ra app.rotation_assignments; def jsonb; me uuid := app.me(); v_rows jsonb; prefix text := 'C' || to_char(current_date, 'YYMMDD') || '-';
begin
  select * into c from app.contracts where id = (p->>'id')::uuid;
  if not found then raise exception 'Learning contract not found' using errcode = 'PT404'; end if;
  select * into ra from app.rotation_assignments where id = c.rotation_id;
  select definition into def from app.template_versions where id = c.template_version_id;
  v_rows := coalesce((select jsonb_object_agg(g.row_key, g.obj) from (select e.row_key, jsonb_build_object(
        'reported', count(*) filter (where e.mark = 'encountered'),
        'certified', count(*) filter (where e.mark = 'encountered' and e.certified_by is not null),
        'read_only', bool_or(e.mark = 'read_only'), 'no_idea', bool_or(e.mark = 'no_idea'),
        'last_logged', max(e.logged_at),
        'entries', jsonb_agg(jsonb_build_object('id', e.id, 'mark', e.mark, 'encounter_ref', e.encounter_ref, 'encounter_date', e.encounter_date,
                    'certified', e.certified_by is not null, 'certified_by', (select full_name from app.people where id = e.certified_by))
                    order by e.logged_at)) as obj
      from app.contract_entries e where e.contract_id = c.id group by e.row_key) g), '{}'::jsonb);
  return jsonb_build_object(
    'id', c.id, 'status', c.status, 'template_code', c.template_code, 'title', def->>'title', 'source_file', def->>'source_file',
    'review_status', (select review_status from app.template_versions where id = c.template_version_id),
    'resident', (select full_name from app.people where id = c.resident_id), 'resident_id', c.resident_id,
    'year_level', app.resident_year_level(c.resident_id, ra.starts_on),
    'rotation', jsonb_build_object('area', (select name from app.rotation_areas where code = ra.area_code), 'starts_on', ra.starts_on, 'ends_on', ra.ends_on),
    'blocks', def->'blocks', 'signoffs_template', def->'signoffs',
    'rows', v_rows,
    'progress', (select jsonb_build_object(
        'rows', count(*),
        'rows_met', count(*) filter (where coalesce((v_rows->(r->>'key')->>'reported')::int, 0)
                                          >= case when r->>'recommended_min' ~ '^[0-9]+$' then (r->>'recommended_min')::int else 1 end),
        'rows_logged', count(*) filter (where v_rows ? (r->>'key')),
        'cases', (select count(distinct e.encounter_ref) from app.contract_entries e where e.contract_id = c.id and e.mark = 'encountered'),
        'entries', (select count(*) from app.contract_entries e where e.contract_id = c.id and e.mark = 'encountered'),
        'certified', (select count(*) from app.contract_entries e where e.contract_id = c.id and e.mark = 'encountered' and e.certified_by is not null))
      from jsonb_array_elements(def->'blocks') b, jsonb_array_elements(b->'rows') r
      where b->>'type' = 'case_table' and r->>'kind' = 'item'),
    'signoffs', coalesce((select jsonb_agg(jsonb_build_object('stage', s.stage, 'slot', s.signer_slot, 'label', s.signer_label,
        'name', (select full_name from app.people where id = s.person_id), 'discussed_on', s.discussed_on, 'signed_at', s.signed_at) order by s.stage, s.signer_slot)
      from app.contract_signoffs s where s.contract_id = c.id), '[]'::jsonb),
    'open_lines', coalesce((select jsonb_agg(jsonb_build_object('stage', l.stage, 'slot', l.slot, 'label', l.label,
        'mine', app.contract_slot_ok(me, c.id, l.slot)) order by l.stage, l.slot) from app.contract_open_lines(c.id) l), '[]'::jsonb),
    'final_opens_on', ra.ends_on - 7,
    'next_code', prefix || lpad((coalesce((select max(substring(e.encounter_ref from length(prefix) + 1)::int)
        from app.contract_entries e join app.contracts c2 on c2.id = e.contract_id
        where c2.resident_id = c.resident_id and e.encounter_ref ~ ('^' || prefix || '[0-9]{2,3}$')), 0) + 1)::text, 2, '0'),
    'additional_goals', c.additional_goals,
    'can', jsonb_build_object('log', c.resident_id = me and c.status <> 'final_signed',
      'certify', app.person_can_evaluate(me, c.resident_id, least(ra.ends_on, greatest(ra.starts_on, current_date))) and c.status <> 'final_signed'));
end $$;

-- ================================================================ resident progress: "so far" like the officer grid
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
        'done', done, 'so_far', so_far, 'due_to_date', so_far, 'full_year', full_year, 'exempt', exempt) order by rule_code)
      from (select rule_code, label, rule_status,
                   count(*) filter (where status = 'completed') done,
                   count(*) filter (where (status = 'open' and period_start <= current_date) or status = 'completed') so_far,
                   count(*) filter (where status <> 'exempt') full_year,
                   count(*) filter (where status = 'exempt') exempt
            from q group by rule_code, label, rule_status) s), '[]'::jsonb),
    'by_month', coalesce((select jsonb_agg(jsonb_build_object('month_no', month_no, 'done', done, 'applicable', applicable)
                                           order by month_no)
      from (select month_no, count(*) filter (where status = 'completed') done, count(*) filter (where status <> 'exempt') applicable
            from q group by month_no) m), '[]'::jsonb),
    'totals', (select jsonb_build_object(
        'done', count(*) filter (where status = 'completed'),
        'so_far', count(*) filter (where (status = 'open' and period_start <= current_date) or status = 'completed'),
        'done_so_far', count(*) filter (where status = 'completed'),
        'due_to_date', count(*) filter (where (status = 'open' and period_start <= current_date) or status = 'completed'),
        'done_due_to_date', count(*) filter (where status = 'completed'),
        'full_year', count(*) filter (where status <> 'exempt'),
        'exempt', count(*) filter (where status = 'exempt')) from q))
$$;

-- An evaluator may discard an "Evaluate now" draft they started and never signed.
create or replace function public.discard_draft(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := app.require_me(); a app.assessments;
begin
  select * into a from app.assessments where id = (p->>'id')::uuid for update;
  if not found or a.evaluator_id <> me or a.started_by <> 'evaluator' or a.status not in ('draft', 'in_progress')
     or a.signed_version is not null then
    raise exception 'Only an unsigned evaluation you started yourself can be discarded' using errcode = 'PT409';
  end if;
  update app.assessments set status = 'cancelled', row_version = row_version + 1, updated_at = now() where id = a.id;
  delete from app.assessment_drafts where assessment_id = a.id;
  perform app.event(a.id, 'cancelled', a.status, 'cancelled', 'Discarded by the evaluator');
  return jsonb_build_object('ok', true);
end $$;

-- Anonymous health check for the sign-in page (no data, no 401 noise in the logs).
create or replace function public.app_status(p jsonb default '{}'::jsonb) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('ready', true, 'mode', coalesce(app.setting('environment')->>'mode', 'demo'))
$$;

-- ================================================================ schedules (Supabase: pg_cron and pg_net)
do $$ begin
  if exists (select 1 from pg_available_extensions where name = 'pg_net') then
    create extension if not exists pg_net;
  end if;
exception when others then raise notice 'pg_net not enabled: %', sqlerrm;
end $$;

create or replace function app.install_schedules() returns text
language plpgsql security definer set search_path = '' as $$
begin
  if to_regnamespace('cron') is null then
    if not exists (select 1 from pg_available_extensions where name = 'pg_cron') then return 'pg_cron not available'; end if;
    create extension if not exists pg_cron;
  end if;
  -- times are UTC: 00:00 and 05:00 UTC = 08:00 and 13:00 Manila; 16:10 UTC = 00:10 Manila
  perform cron.schedule('portfolio-push', '* * * * *', 'select app.kick_push()');
  perform cron.schedule('portfolio-reminders', '0 0,5 * * *', 'select app.run_reminders()');
  perform cron.schedule('portfolio-expire', '10 16 * * *', 'select app.expire_requests()');
  return 'scheduled';
exception when others then
  return 'not scheduled: ' || sqlerrm;
end $$;
select app.install_schedules();

-- ================================================================ grants
revoke execute on all functions in schema public from public;
revoke execute on all functions in schema public from anon;
grant execute on all functions in schema public to authenticated;
revoke execute on all functions in schema app from public;
revoke execute on all functions in schema app from anon;
grant execute on all functions in schema app to authenticated;
grant execute on function public.app_status(jsonb) to anon;
revoke execute on function public.push_claim(jsonb) from authenticated;
revoke execute on function public.push_report(jsonb) from authenticated;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function public.push_claim(jsonb) to service_role;
    grant execute on function public.push_report(jsonb) to service_role;
  end if;
end $$;
revoke execute on function app.secret(text) from authenticated;
revoke execute on function app.live_emit(text, text, jsonb) from authenticated;
revoke execute on function app.install_live_policy() from authenticated;
revoke execute on function app.install_schedules() from authenticated;
revoke execute on function app.run_reminders(timestamptz) from authenticated;
revoke execute on function app.expire_requests() from authenticated;
revoke execute on function app.kick_push() from authenticated;
revoke execute on function app.notify_once(uuid, text, text, text, text, text, text) from authenticated;
