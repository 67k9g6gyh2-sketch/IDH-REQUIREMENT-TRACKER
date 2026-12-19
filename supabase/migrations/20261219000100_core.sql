-- IDH IM Residency Portfolio — core schema
-- Tables live in schema `app`, which PostgREST does not expose: clients reach data only through the functions in
-- `public` (20261219000300_api.sql). Row-level security on every `app` table is the second line of defence and is
-- what the read functions (security invoker) run under.
-- All timestamps are timestamptz (stored UTC); the app displays Asia/Manila.

create extension if not exists pgcrypto with schema extensions;
create schema if not exists app;
revoke all on schema app from public;
grant usage on schema app to authenticated, service_role;

-- ---------------------------------------------------------------- enums
create type app.app_role as enum (
  'resident', 'consultant', 'training_core', 'training_officer', 'assistant_training_officer',
  'section_head', 'chair', 'account_admin');

create type app.assessment_status as enum (
  'draft',        -- evaluator started "Evaluate now" without a request
  'requested',    -- resident asked; evaluator has not answered
  'accepted',     -- evaluator accepted; not yet scored
  'in_progress',  -- evaluator has saved scores privately
  'returned',     -- evaluator returned resident-owned information for correction
  'signed',       -- evaluator signed; content locked; awaiting other signatures or release
  'released',     -- feedback visible to the resident
  'acknowledged', -- resident acknowledged receipt
  'declined', 'cancelled', 'expired');

create type app.review_status as enum (
  'needs_review', 'extracted_unverified', 'verified', 'published', 'reference_only', 'excluded_patient_identifiers');

create type app.requirement_status as enum ('open', 'completed', 'exempt', 'cancelled');

create type app.contract_mark as enum ('encountered', 'read_only', 'no_idea');

-- ---------------------------------------------------------------- people and roles
create table app.people (
  id uuid primary key default gen_random_uuid(),
  user_id uuid unique references auth.users (id) on delete set null,
  email text not null,
  full_name text not null check (length(trim(full_name)) between 2 and 120),
  display_title text,
  active boolean not null default true,
  invited_at timestamptz,
  activated_at timestamptz,
  created_at timestamptz not null default now()
);
create unique index people_email_key on app.people (lower(email));

create table app.role_assignments (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null references app.people (id),
  role app.app_role not null,
  section text,                       -- e.g. 'Cardiology' for a section head; null = department
  starts_on date not null default current_date,
  ends_on date,
  granted_by uuid not null references app.people (id),
  revoked_at timestamptz,
  revoked_by uuid references app.people (id),
  reason text,
  created_at timestamptz not null default now(),
  check (granted_by <> person_id),     -- nobody grants themselves a role
  check (ends_on is null or ends_on >= starts_on)
);
create index on app.role_assignments (person_id) where revoked_at is null;

create table app.academic_years (
  id uuid primary key default gen_random_uuid(),
  label text not null unique,
  starts_on date not null,
  ends_on date not null,
  check (ends_on > starts_on)
);

create table app.residents (
  person_id uuid primary key references app.people (id),
  resident_code text not null unique,  -- opaque code shown on exports
  training_started_on date not null
);

-- Year level per academic year; promotion adds a row and never edits the old one.
create table app.resident_year_levels (
  id uuid primary key default gen_random_uuid(),
  resident_id uuid not null references app.residents (person_id),
  academic_year_id uuid not null references app.academic_years (id),
  year_level smallint not null check (year_level between 1 and 3),
  section text,
  recorded_by uuid references app.people (id),
  recorded_at timestamptz not null default now(),
  unique (resident_id, academic_year_id)
);

create table app.rotation_areas (
  code text primary key,
  name text not null,
  section text,
  contract_template text           -- Form 13 template used in this rotation, if any
);

create table app.rotation_assignments (
  id uuid primary key default gen_random_uuid(),
  resident_id uuid not null references app.residents (person_id),
  area_code text not null references app.rotation_areas (code),
  academic_year_id uuid not null references app.academic_years (id),
  starts_on date not null,
  ends_on date not null,
  supervisor_id uuid references app.people (id),
  status text not null default 'active' check (status in ('active', 'replaced', 'cancelled')),
  created_by uuid references app.people (id),
  created_at timestamptz not null default now(),
  check (ends_on >= starts_on)
);
create index on app.rotation_assignments (resident_id, starts_on);

-- Who may evaluate / mentor whom. A row scoped to an area covers every resident rotating there in the dates.
create table app.supervision (
  id uuid primary key default gen_random_uuid(),
  supervisor_id uuid not null references app.people (id),
  resident_id uuid references app.residents (person_id),
  area_code text references app.rotation_areas (code),
  relation text not null check (relation in ('evaluator', 'mentor')),
  starts_on date not null,
  ends_on date not null,
  created_by uuid not null references app.people (id),
  created_at timestamptz not null default now(),
  revoked_at timestamptz,
  check (resident_id is not null or area_code is not null),
  check (resident_id is null or supervisor_id <> resident_id),
  check (ends_on >= starts_on)
);

-- ---------------------------------------------------------------- sources and templates
create table app.source_documents (
  id serial primary key,
  filename text not null unique,
  printed_label text,
  printed_number text,
  filename_number text,
  pages int,
  edition text,
  template_code text,
  template_version int,
  review_status app.review_status not null,
  notes text
);

create table app.templates (
  code text primary key,
  form_no text not null,
  title text not null,
  kind text not null,
  completion_condition text not null default 'acknowledged'
    check (completion_condition in ('signed', 'released', 'acknowledged', 'reviewed'))
);

create table app.template_versions (
  id uuid primary key default gen_random_uuid(),
  template_code text not null references app.templates (code),
  version int not null,
  definition jsonb not null,
  review_status app.review_status not null,
  verified_by uuid references app.people (id),
  published_at timestamptz,
  created_at timestamptz not null default now(),
  unique (template_code, version)
);

create table app.template_flags (
  id uuid primary key default gen_random_uuid(),
  template_version_id uuid not null references app.template_versions (id),
  path text,
  note text not null,
  status text not null default 'open' check (status in ('open', 'resolved')),
  resolved_by uuid references app.people (id),
  resolved_note text,
  resolved_at timestamptz
);

-- Department settings. Anything the forms do not state is stored here as 'proposed' until confirmed.
create table app.settings (
  key text primary key,
  value jsonb not null,
  status text not null default 'proposed' check (status in ('proposed', 'confirmed')),
  note text,
  updated_by uuid references app.people (id),
  updated_at timestamptz not null default now()
);

-- ---------------------------------------------------------------- requirement rules and instances
create table app.rulesets (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  effective_from date not null,
  status text not null default 'draft' check (status in ('draft', 'active', 'retired')),
  source_note text,
  created_by uuid references app.people (id),
  created_at timestamptz not null default now()
);

create table app.requirement_rules (
  id uuid primary key default gen_random_uuid(),
  ruleset_id uuid not null references app.rulesets (id),
  code text not null,
  label text not null,
  template_code text references app.templates (code),  -- null for exams and conferences entered by staff
  activity text not null,                              -- minicex, cbd, omt, reflection, msf, long_exam, osce_oral, rite, dops ...
  year_levels smallint[] not null default '{1,2,3}',
  months smallint[] not null,                          -- training months M1..M12
  per_month int not null default 1 check (per_month between 1 and 10),
  status text not null default 'draft' check (status in ('draft', 'confirmed', 'unresolved')),
  note text,
  unique (ruleset_id, code)
);

create table app.requirements (
  id uuid primary key default gen_random_uuid(),
  resident_id uuid not null references app.residents (person_id),
  rule_id uuid not null references app.requirement_rules (id),
  academic_year_id uuid not null references app.academic_years (id),
  month_no smallint not null check (month_no between 1 and 12),
  slot smallint not null default 1,
  period_start date not null,
  period_end date not null,
  due_on date not null,
  status app.requirement_status not null default 'open',
  completed_by uuid,                     -- assessment that satisfied it (FK added below)
  completed_at timestamptz,
  exemption_reason text,
  exempted_by uuid references app.people (id),
  created_at timestamptz not null default now(),
  unique (resident_id, rule_id, academic_year_id, month_no, slot),
  check (status <> 'exempt' or (exemption_reason is not null and exempted_by is not null))
);
create index on app.requirements (resident_id, due_on);

-- ---------------------------------------------------------------- assessments
create sequence app.request_no_seq;

create table app.assessments (
  id uuid primary key default gen_random_uuid(),
  request_code text not null unique,
  template_code text not null references app.templates (code),
  template_version_id uuid not null references app.template_versions (id),
  resident_id uuid not null references app.residents (person_id),
  evaluator_id uuid not null references app.people (id),
  requirement_id uuid references app.requirements (id),
  rotation_id uuid references app.rotation_assignments (id),
  year_level smallint,
  encounter_ref text check (encounter_ref ~ '^[A-Za-z0-9][A-Za-z0-9._-]{1,39}$'),  -- opaque code, never a chart number
  encounter_date date,
  resident_note text,                    -- resident-owned: de-identified context
  proposed_cases text[] check (proposed_cases is null or cardinality(proposed_cases) <= 6),  -- CbD: resident proposes, evaluator selects one
  evaluation_type text check (evaluation_type in ('formative', 'summative')),
  skill_key text,                        -- DOPS skill
  status app.assessment_status not null,
  started_by text not null check (started_by in ('resident', 'evaluator')),
  client_token uuid not null,            -- idempotency key from the device that created it
  due_on date,
  decline_reason text,
  return_reason text,
  signed_version int,
  signed_at timestamptz,
  released_at timestamptz,
  acknowledged_at timestamptz,
  outcome text check (outcome in ('meets_mpl', 'below_mpl', 'incomplete', 'not_scored')),
  credited boolean not null default false,
  reassessment_of uuid references app.assessments (id),
  row_version int not null default 1,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (started_by, client_token),
  check (evaluator_id <> resident_id)
);
create index on app.assessments (resident_id, status);
create index on app.assessments (evaluator_id, status);
alter table app.requirements add constraint requirements_completed_by_fk
  foreign key (completed_by) references app.assessments (id);
-- one live request per requirement and evaluator
create unique index assessments_one_open_per_requirement on app.assessments (requirement_id, evaluator_id)
  where requirement_id is not null and status in ('requested', 'accepted', 'in_progress', 'returned', 'draft');

-- Evaluator's private working copy. Only the evaluator can read it.
create table app.assessment_drafts (
  assessment_id uuid primary key references app.assessments (id),
  responses jsonb not null default '{}'::jsonb,
  saved_at timestamptz not null default now(),
  saved_by uuid not null references app.people (id)
);

-- Signed, immutable versions. A correction adds version n+1 with a reason; nothing is edited in place.
create table app.assessment_versions (
  id uuid primary key default gen_random_uuid(),
  assessment_id uuid not null references app.assessments (id),
  version int not null,
  template_version_id uuid not null references app.template_versions (id),
  responses jsonb not null,
  computed jsonb not null,
  signed_by uuid not null references app.people (id),
  signer_role text not null,
  attestation text not null,
  correction_reason text,
  signed_at timestamptz not null default now(),
  unique (assessment_id, version),
  check (version = 1 or correction_reason is not null)
);

create table app.signatures (
  id uuid primary key default gen_random_uuid(),
  assessment_id uuid not null references app.assessments (id),
  version int not null,
  person_id uuid not null references app.people (id),
  signer_role text not null,
  kind text not null check (kind in ('attestation', 'acknowledgement', 'review')),
  statement text not null,
  signed_at timestamptz not null default now(),
  unique (assessment_id, version, person_id, kind)
);

create table app.assessment_events (
  id bigserial primary key,
  assessment_id uuid not null references app.assessments (id),
  actor_id uuid references app.people (id),
  action text not null,
  from_status app.assessment_status,
  to_status app.assessment_status,
  note text,
  at timestamptz not null default now()
);

-- DOPS four-step teaching, recorded per resident and skill before any summative attempt
create table app.dops_teaching (
  id uuid primary key default gen_random_uuid(),
  resident_id uuid not null references app.residents (person_id),
  skill_key text not null,
  step smallint not null check (step between 1 and 4),
  teacher_id uuid not null references app.people (id),
  done_on date not null,
  recorded_at timestamptz not null default now(),
  unique (resident_id, skill_key, step)
);

-- ---------------------------------------------------------------- resident-authored items (self-assessment, reflection)
create table app.resident_submissions (
  id uuid primary key default gen_random_uuid(),
  template_code text not null references app.templates (code),
  template_version_id uuid not null references app.template_versions (id),
  resident_id uuid not null references app.residents (person_id),
  requirement_id uuid references app.requirements (id),
  rotation_id uuid references app.rotation_assignments (id),
  title text,
  trigger text check (trigger in ('scheduled', 'event')),
  content jsonb not null default '{}'::jsonb,
  status text not null default 'draft' check (status in ('draft', 'submitted', 'reviewed', 'returned')),
  submitted_at timestamptz,
  reviewer_id uuid references app.people (id),
  review jsonb,
  reviewed_at timestamptz,
  acknowledged_at timestamptz,
  row_version int not null default 1,
  client_token uuid not null unique,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- ---------------------------------------------------------------- MSF (resident Form 8 and faculty Form 18)
create table app.msf_campaigns (
  id uuid primary key default gen_random_uuid(),
  template_code text not null references app.templates (code) check (template_code in ('F08-MSF-RES', 'F18-MSF-FAC')),
  template_version_id uuid not null references app.template_versions (id),
  subject_id uuid not null references app.people (id),
  subject_capacity text not null check (subject_capacity in ('resident', 'training_core', 'chair', 'training_officer')),
  requirement_id uuid references app.requirements (id),
  period_label text not null,
  closes_on date not null,
  min_group_size int not null default 3 check (min_group_size >= 1),
  reviewer_id uuid references app.people (id),   -- independent reviewer; never the subject
  status text not null default 'open' check (status in ('open', 'closed', 'reviewed', 'released')),
  released_at timestamptz,
  created_by uuid not null references app.people (id),
  created_at timestamptz not null default now(),
  check (reviewer_id is null or reviewer_id <> subject_id),
  check (template_code <> 'F08-MSF-RES' or subject_capacity = 'resident'),
  check (template_code <> 'F18-MSF-FAC' or subject_capacity <> 'resident')
);

-- Who was asked. Kept apart from the answers; reports never join the two.
create table app.msf_invitations (
  id uuid primary key default gen_random_uuid(),
  campaign_id uuid not null references app.msf_campaigns (id),
  respondent_id uuid not null references app.people (id),
  respondent_group text not null,   -- consultant, resident_peer, nurse, other_staff ...
  status text not null default 'pending' check (status in ('pending', 'submitted', 'withdrawn')),
  invited_at timestamptz not null default now(),
  unique (campaign_id, respondent_id)
);

create table app.msf_responses (
  id uuid primary key default gen_random_uuid(),
  campaign_id uuid not null references app.msf_campaigns (id),
  invitation_id uuid not null unique references app.msf_invitations (id),
  respondent_group text not null,
  profession_position text,
  answers jsonb not null,          -- {"A.1": 4, "A.2": "NA", ...}; unanswered keys are absent
  narrative jsonb not null default '{}'::jsonb,
  submitted_at timestamptz not null default now()
);

-- ---------------------------------------------------------------- learning contracts (Form 13)
create table app.contracts (
  id uuid primary key default gen_random_uuid(),
  resident_id uuid not null references app.residents (person_id),
  rotation_id uuid not null references app.rotation_assignments (id),
  template_code text not null references app.templates (code),
  template_version_id uuid not null references app.template_versions (id),
  additional_goals text,
  ethical_issues text,
  status text not null default 'open' check (status in ('open', 'initial_signed', 'final_signed')),
  created_at timestamptz not null default now(),
  unique (rotation_id)
);

create table app.contract_entries (
  id uuid primary key default gen_random_uuid(),
  contract_id uuid not null references app.contracts (id),
  row_key text not null,
  mark app.contract_mark not null,
  encounter_ref text check (encounter_ref ~ '^[A-Za-z0-9][A-Za-z0-9._-]{1,39}$'),
  encounter_date date,
  logged_by uuid not null references app.people (id),
  logged_at timestamptz not null default now(),
  certified_by uuid references app.people (id),
  certified_at timestamptz,
  check (mark <> 'encountered' or encounter_ref is not null),
  check (certified_by is null or mark = 'encountered')
);
-- the same case is linked to a row once
create unique index contract_entries_once on app.contract_entries (contract_id, row_key, encounter_ref)
  where encounter_ref is not null;
create unique index contract_entries_one_mark on app.contract_entries (contract_id, row_key, mark)
  where mark in ('read_only', 'no_idea');

create table app.contract_signoffs (
  id uuid primary key default gen_random_uuid(),
  contract_id uuid not null references app.contracts (id),
  stage text not null check (stage in ('initial', 'final')),
  signer_slot smallint not null check (signer_slot between 1 and 4),
  signer_label text not null,
  person_id uuid not null references app.people (id),
  discussed_on date not null,
  signed_at timestamptz not null default now(),
  unique (contract_id, stage, signer_slot)
);

-- ---------------------------------------------------------------- conferences, exams
create table app.conferences (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('grand_rounds', 'case_management', 'mortality_morbidity', 'special')),
  held_on date not null,
  case_ref text check (case_ref ~ '^[A-Za-z0-9][A-Za-z0-9._-]{1,39}$'),
  title text not null,
  presenter_id uuid references app.residents (person_id),
  moderator_id uuid references app.people (id),
  reactor_ids uuid[] not null default '{}',
  consultants_present uuid[] not null default '{}',
  evidence_note text,
  created_by uuid not null references app.people (id),
  created_at timestamptz not null default now()
);

create table app.exam_results (
  id uuid primary key default gen_random_uuid(),
  resident_id uuid not null references app.residents (person_id),
  exam_kind text not null check (exam_kind in ('long_exam', 'short_exam', 'rite', 'osce_oral')),
  academic_year_id uuid not null references app.academic_years (id),
  month_no smallint check (month_no between 1 and 12),
  held_on date not null,
  score numeric(6,2) not null,
  max_score numeric(6,2) not null check (max_score > 0),
  entered_by uuid not null references app.people (id),
  verified_by uuid references app.people (id),
  verified_at timestamptz,
  check (score >= 0 and score <= max_score),
  check (verified_by is null or verified_by <> entered_by)
);

-- ---------------------------------------------------------------- notifications and audit
create table app.notifications (
  id bigserial primary key,
  person_id uuid not null references app.people (id),
  kind text not null,
  title text not null,             -- never contains scores, feedback or patient details
  link text,
  created_at timestamptz not null default now(),
  read_at timestamptz
);
create index on app.notifications (person_id, created_at desc);

create table app.audit_log (
  id bigserial primary key,
  at timestamptz not null default now(),
  actor_id uuid,
  action text not null,
  entity text not null,
  entity_id text,
  detail jsonb
);
