-- Identity helpers and row-level security.
-- Helpers are security definer so policies can call them without recursion; each sets an empty search_path.

create or replace function app.me() returns uuid
language sql stable security definer set search_path = '' as $$
  select p.id from app.people p where p.user_id = auth.uid() and p.active
$$;

create or replace function app.person_has_role(p_person uuid, p_role app.app_role, p_on date default current_date)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from app.role_assignments r
    where r.person_id = p_person and r.role = p_role and r.revoked_at is null
      and r.starts_on <= p_on and (r.ends_on is null or r.ends_on >= p_on))
$$;

create or replace function app.has_role(p_role app.app_role, p_on date default current_date)
returns boolean language sql stable security definer set search_path = '' as $$
  select app.person_has_role(app.me(), p_role, p_on)
$$;

create or replace function app.current_ay(p_on date default current_date) returns uuid
language sql stable security definer set search_path = '' as $$
  select id from app.academic_years where p_on between starts_on and ends_on order by starts_on desc limit 1
$$;

create or replace function app.resident_section(p_resident uuid, p_on date default current_date) returns text
language sql stable security definer set search_path = '' as $$
  select y.section from app.resident_year_levels y
  where y.resident_id = p_resident and y.academic_year_id = app.current_ay(p_on)
$$;

-- Training Officer (department) or an Assistant Training Officer whose delegated section covers the resident.
create or replace function app.person_is_officer_for(p_person uuid, p_resident uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select p_person is not null and p_person <> p_resident and (
    app.person_has_role(p_person, 'training_officer')
    or exists (select 1 from app.role_assignments r
               where r.person_id = p_person and r.role = 'assistant_training_officer' and r.revoked_at is null
                 and r.starts_on <= current_date and (r.ends_on is null or r.ends_on >= current_date)
                 and (r.section is null or r.section = app.resident_section(p_resident))))
$$;

create or replace function app.is_officer() returns boolean
language sql stable security definer set search_path = '' as $$
  select app.has_role('training_officer') or app.has_role('assistant_training_officer')
$$;

create or replace function app.is_mentor_of(p_person uuid, p_resident uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from app.supervision s
                 where s.supervisor_id = p_person and s.resident_id = p_resident and s.relation = 'mentor'
                   and s.revoked_at is null and current_date between s.starts_on and s.ends_on)
         and app.person_has_role(p_person, 'training_core')
$$;

-- Portfolio-level oversight: officer for the resident, or Training Core mentor of the resident.
create or replace function app.can_oversee(p_resident uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.me() is not null and app.me() <> p_resident
     and (app.person_is_officer_for(app.me(), p_resident) or app.is_mentor_of(app.me(), p_resident))
$$;

-- May p_person evaluate p_resident on p_on? Only through an assignment: evaluator/mentor supervision, an area
-- assignment covering the resident's rotation, or being the named supervisor of that rotation.
create or replace function app.person_can_evaluate(p_person uuid, p_resident uuid, p_on date default current_date)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_person is not null and p_person <> p_resident
    and exists (select 1 from app.people x where x.id = p_person and x.active)
    and (app.person_has_role(p_person, 'consultant', p_on) or app.person_has_role(p_person, 'training_core', p_on)
         or app.person_has_role(p_person, 'training_officer', p_on)
         or app.person_has_role(p_person, 'assistant_training_officer', p_on)
         or app.person_has_role(p_person, 'section_head', p_on) or app.person_has_role(p_person, 'chair', p_on))
    and (
      exists (select 1 from app.supervision s
              where s.supervisor_id = p_person and s.revoked_at is null and p_on between s.starts_on and s.ends_on
                and (s.resident_id = p_resident
                     or (s.resident_id is null and exists (
                           select 1 from app.rotation_assignments ra
                           where ra.resident_id = p_resident and ra.area_code = s.area_code and ra.status = 'active'
                             and p_on between ra.starts_on and ra.ends_on))))
      or exists (select 1 from app.rotation_assignments ra
                 where ra.resident_id = p_resident and ra.supervisor_id = p_person and ra.status = 'active'
                   and p_on between ra.starts_on and ra.ends_on))
$$;

-- Anyone with a current reason to see a resident's name, year and rotation.
create or replace function app.can_see_resident(p_resident uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.me() = p_resident or app.can_oversee(p_resident)
      or app.person_can_evaluate(app.me(), p_resident)
      or exists (select 1 from app.assessments a where a.resident_id = p_resident and a.evaluator_id = app.me())
$$;

-- ---------------------------------------------------------------- grants
grant select on all tables in schema app to authenticated;
revoke select on app.msf_responses from authenticated;
revoke select on app.audit_log from authenticated;
revoke select on app.people from authenticated;
grant select (id, full_name, display_title, active) on app.people to authenticated;
revoke execute on all functions in schema app from public;
grant execute on all functions in schema app to authenticated;

-- ---------------------------------------------------------------- policies
do $$ declare t text; begin
  foreach t in array array['people','role_assignments','academic_years','residents','resident_year_levels',
    'rotation_areas','rotation_assignments','supervision','source_documents','templates','template_versions',
    'template_flags','settings','rulesets','requirement_rules','requirements','assessments','assessment_drafts',
    'assessment_versions','signatures','assessment_events','dops_teaching','resident_submissions','msf_campaigns',
    'msf_invitations','msf_responses','contracts','contract_entries','contract_signoffs','conferences',
    'exam_results','notifications','audit_log'] loop
    execute format('alter table app.%I enable row level security', t);
    execute format('alter table app.%I force row level security', t);
  end loop;
end $$;

-- reference data: readable by any signed-in, active person
create policy ref_read on app.academic_years for select to authenticated using (app.me() is not null);
create policy ref_read on app.rotation_areas for select to authenticated using (app.me() is not null);
create policy ref_read on app.source_documents for select to authenticated using (app.me() is not null);
create policy ref_read on app.templates for select to authenticated using (app.me() is not null);
create policy ref_read on app.template_versions for select to authenticated using (app.me() is not null);
create policy ref_read on app.template_flags for select to authenticated using (app.me() is not null);
create policy ref_read on app.settings for select to authenticated using (app.me() is not null);
create policy ref_read on app.rulesets for select to authenticated using (app.me() is not null);
create policy ref_read on app.requirement_rules for select to authenticated using (app.me() is not null);
create policy ref_read on app.conferences for select to authenticated using (app.me() is not null);

-- directory: names of active colleagues (email is not granted)
create policy directory on app.people for select to authenticated using (app.me() is not null and (active or id = app.me()));

create policy own_or_admin on app.role_assignments for select to authenticated
  using (person_id = app.me() or app.is_officer() or app.has_role('account_admin'));

create policy resident_visible on app.residents for select to authenticated using (app.can_see_resident(person_id));
create policy resident_visible on app.resident_year_levels for select to authenticated using (app.can_see_resident(resident_id));
create policy resident_visible on app.rotation_assignments for select to authenticated
  using (app.can_see_resident(resident_id) or supervisor_id = app.me());
create policy supervision_visible on app.supervision for select to authenticated
  using (supervisor_id = app.me() or resident_id = app.me() or app.is_officer());

create policy own_or_oversee on app.requirements for select to authenticated
  using (resident_id = app.me() or app.can_oversee(resident_id));

create policy participants on app.assessments for select to authenticated
  using (resident_id = app.me() or evaluator_id = app.me() or app.can_oversee(resident_id));
create policy evaluator_only on app.assessment_drafts for select to authenticated
  using (exists (select 1 from app.assessments a where a.id = assessment_id and a.evaluator_id = app.me()));
create policy signed_content on app.assessment_versions for select to authenticated
  using (exists (select 1 from app.assessments a where a.id = assessment_id and (
    a.evaluator_id = app.me() or app.can_oversee(a.resident_id)
    or (a.resident_id = app.me() and a.released_at is not null))));
create policy signed_content on app.signatures for select to authenticated
  using (exists (select 1 from app.assessments a where a.id = assessment_id and (
    a.evaluator_id = app.me() or app.can_oversee(a.resident_id)
    or (a.resident_id = app.me() and a.released_at is not null))));
create policy participants on app.assessment_events for select to authenticated
  using (exists (select 1 from app.assessments a where a.id = assessment_id and (
    a.resident_id = app.me() or a.evaluator_id = app.me() or app.can_oversee(a.resident_id))));

create policy participants on app.dops_teaching for select to authenticated
  using (resident_id = app.me() or teacher_id = app.me() or app.can_oversee(resident_id));

create policy author_or_reviewer on app.resident_submissions for select to authenticated
  using (resident_id = app.me()
         or (status <> 'draft' and (reviewer_id = app.me() or app.can_oversee(resident_id))));

create policy campaign_meta on app.msf_campaigns for select to authenticated
  using (subject_id = app.me() or reviewer_id = app.me() or created_by = app.me()
         or (subject_capacity = 'resident' and app.can_oversee(subject_id))
         or exists (select 1 from app.msf_invitations i where i.campaign_id = msf_campaigns.id and i.respondent_id = app.me()));
create policy own_invitation on app.msf_invitations for select to authenticated using (respondent_id = app.me());
-- app.msf_responses: no select policy and no grant; only the report functions read it.

create policy contract_visible on app.contracts for select to authenticated
  using (resident_id = app.me() or app.can_oversee(resident_id)
         or exists (select 1 from app.rotation_assignments ra where ra.id = rotation_id
                    and app.person_can_evaluate(app.me(), ra.resident_id, least(ra.ends_on, greatest(ra.starts_on, current_date)))));
create policy contract_visible on app.contract_entries for select to authenticated
  using (exists (select 1 from app.contracts c where c.id = contract_id));
create policy contract_visible on app.contract_signoffs for select to authenticated
  using (exists (select 1 from app.contracts c where c.id = contract_id));

create policy own_or_officer on app.exam_results for select to authenticated
  using ((resident_id = app.me() and verified_by is not null) or app.person_is_officer_for(app.me(), resident_id));

create policy own on app.notifications for select to authenticated using (person_id = app.me());
