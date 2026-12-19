-- DOPS rules, MSF confidentiality and Form 18 section E, learning contracts, exports, reassignment, CbD, reflection.
\set ON_ERROR_STOP 1
set role authenticated;

-- ================================================================ DOPS (res3, evaluated by the Training Officer)
-- every mandatory attempt also scores the 10 general-assessment items (Form 7 p. 11), here all 8
create or replace function pg_temp.g(p_resp jsonb) returns jsonb language sql as $$
  select jsonb_set(p_resp, '{scores}', (p_resp->'scores') || (select jsonb_object_agg('M1.G' || n, 8) from generate_series(1, 10) n)) $$;
select t.claims('to@demo.idh.test');
select (public.start_evaluation(jsonb_build_object('resident_id', t.pid('res3@demo.idh.test'), 'template_code', 'F07-DOPS',
        'skill_key', 'M1', 'evaluation_type', 'summative', 'client_token', gen_random_uuid())))->>'id' as d1 \gset
select t.fails(format($$select public.sign_assessment(jsonb_build_object('id', %L, 'row_version', %s, 'attest', true, 'responses',
  pg_temp.g('{"evaluation_type":"summative","assistance":"without_assist","scores":{"M1.1":8,"M1.2":8,"M1.3":8,"M1.4":8,"M1.5":8,"M1.6":8,"M1.7":8,"M1.8":8}}'::jsonb)))$$,
  :'d1', t.rv(:'d1')), 'PT409', 'summative DOPS is refused before the four teaching steps');
select public.record_dops_teaching(jsonb_build_object('resident_id', t.pid('res3@demo.idh.test'), 'skill_key', 'M1', 'step', s)) from generate_series(1, 4) s \g /dev/null
-- a missed step: allowed to sign, recorded as incomplete, never credited, repeat indicated
select (public.sign_assessment(jsonb_build_object('id', :'d1', 'row_version', t.rv(:'d1'), 'attest', true, 'responses',
  pg_temp.g('{"evaluation_type":"summative","assistance":"without_assist","scores":{"M1.1":8,"M1.2":8,"M1.3":8,"M1.4":8,"M1.5":8,"M1.6":8,"M1.7":8}}'::jsonb))))->'computed' as dc \gset
select t.ok((:'dc'::jsonb)->>'step_missed' = 'true' and (:'dc'::jsonb)->'missed_steps' = '["M1.8"]', 'a missed step is detected (M1.8)');
select t.claims('res3@demo.idh.test');
select public.acknowledge(jsonb_build_object('id', :'d1', 'row_version', t.rv(:'d1'))) \g /dev/null
select t.ok((public.resident_home()->'reassessments') @> jsonb_build_array(jsonb_build_object('id', :'d1')), 'missed step → repeat indicated');
select t.ok((select not credited from app.assessments where id = :'d1'), 'attempt with a missed step earns no credit');
-- assisted mandatory skill: no credit
select t.claims('to@demo.idh.test');
select (public.start_evaluation(jsonb_build_object('resident_id', t.pid('res3@demo.idh.test'), 'template_code', 'F07-DOPS',
        'skill_key', 'M1', 'client_token', gen_random_uuid())))->>'id' as d2 \gset
select public.sign_assessment(jsonb_build_object('id', :'d2', 'row_version', t.rv(:'d2'), 'attest', true, 'responses',
  pg_temp.g('{"evaluation_type":"summative","assistance":"with_assist","scores":{"M1.1":9,"M1.2":9,"M1.3":9,"M1.4":9,"M1.5":9,"M1.6":9,"M1.7":9,"M1.8":9}}'::jsonb))) \g /dev/null
-- qualifying: unassisted, every step >= 7
select (public.start_evaluation(jsonb_build_object('resident_id', t.pid('res3@demo.idh.test'), 'template_code', 'F07-DOPS',
        'skill_key', 'M1', 'client_token', gen_random_uuid())))->>'id' as d3 \gset
select public.sign_assessment(jsonb_build_object('id', :'d3', 'row_version', t.rv(:'d3'), 'attest', true, 'responses',
  pg_temp.g('{"evaluation_type":"summative","assistance":"without_assist","scores":{"M1.1":7,"M1.2":8,"M1.3":9,"M1.4":7,"M1.5":8,"M1.6":7,"M1.7":8,"M1.8":7}}'::jsonb))) \g /dev/null
select (public.start_evaluation(jsonb_build_object('resident_id', t.pid('res3@demo.idh.test'), 'template_code', 'F07-DOPS',
        'skill_key', 'M1', 'client_token', gen_random_uuid())))->>'id' as d4 \gset
select public.sign_assessment(jsonb_build_object('id', :'d4', 'row_version', t.rv(:'d4'), 'attest', true, 'responses',
  pg_temp.g('{"evaluation_type":"summative","assistance":"without_assist","scores":{"M1.1":9,"M1.2":9,"M1.3":9,"M1.4":9,"M1.5":9,"M1.6":9,"M1.7":9,"M1.8":9}}'::jsonb))) \g /dev/null
select t.claims('res3@demo.idh.test');
select public.acknowledge(jsonb_build_object('id', x, 'row_version', t.rv(x))) from unnest(array[:'d2', :'d3', :'d4']::uuid[]) x \g /dev/null
select t.ok((select not credited from app.assessments where id = :'d2'), 'mandatory skill done with assistance earns no credit');
select t.ok((select credited from app.assessments where id = :'d3'), 'unassisted summative with every step >= 7 is the qualifying result');
select t.ok((select not credited from app.assessments where id = :'d4'), 'a second qualifying summative for the same skill adds no credit');
select t.ok((select count(*) from app.assessments where resident_id = t.pid('res3@demo.idh.test') and template_code = 'F07-DOPS') = 4,
            'all four attempts are preserved');
select t.ok(jsonb_array_length((select x->'attempts' from jsonb_array_elements(public.dops_history('{}')) x where x->>'skill' = 'M1')) = 4
            and jsonb_array_length((select x->'teaching_steps' from jsonb_array_elements(public.dops_history('{}')) x where x->>'skill' = 'M1')) = 4,
            'DOPS history lists teaching steps and every attempt');

-- ================================================================ reassignment
select t.claims('res4@demo.idh.test');
select (public.request_assessment(jsonb_build_object('template_code', 'F05-MINICEX', 'evaluator_id', t.pid('chair@demo.idh.test'),
        'client_token', gen_random_uuid())))->>'id' as r1 \gset
select t.claims('chair@demo.idh.test');
select public.respond_request(jsonb_build_object('id', :'r1', 'row_version', t.rv(:'r1'), 'decision', 'decline', 'reason', 'On leave this week')) \g /dev/null
select t.claims('to@demo.idh.test');
select t.fails(format($$select public.reassign_assessment(jsonb_build_object('id', %L, 'row_version', %s, 'evaluator_id', %L, 'reason', 'x'))$$,
  :'r1', t.rv(:'r1'), t.pid('consultant2@demo.idh.test')), 'PT403', 'reassignment to an unassigned consultant is refused');
select public.admin_assign_supervision(jsonb_build_object('supervisor_id', t.pid('consultant2@demo.idh.test'), 'resident_id', t.pid('res4@demo.idh.test'),
  'relation', 'evaluator', 'starts_on', '2026-12-01', 'ends_on', '2027-11-30')) \g /dev/null
select t.ok((public.officer_grid('{}')->'unassigned') @> jsonb_build_array(jsonb_build_object('id', :'r1')), 'declined request shows as unassigned to the officer');
select t.ok(public.reassign_assessment(jsonb_build_object('id', :'r1', 'row_version', t.rv(:'r1'), 'evaluator_id',
  t.pid('consultant2@demo.idh.test'), 'reason', 'Chair on leave'))->>'ok' = 'true', 'officer reassigns to a newly assigned evaluator');
select t.claims('chair@demo.idh.test');
select t.fails(format($$select public.get_assessment(jsonb_build_object('id', %L))$$, :'r1'), 'PT404', 'previous evaluator loses access after reassignment');
select t.claims('consultant2@demo.idh.test');
select t.ok((public.evaluator_queue()->'pending') @> jsonb_build_array(jsonb_build_object('id', :'r1')), 'new evaluator sees it pending');

-- ================================================================ CbD: resident proposes cases, evaluator selects one
select t.claims('res2@demo.idh.test');
select (public.request_assessment(jsonb_build_object('template_code', 'F06-CBD', 'evaluator_id', t.pid('consultant@demo.idh.test'),
        'client_token', gen_random_uuid())))->>'id' as c1 \gset
select public.propose_cases(jsonb_build_object('id', :'c1', 'row_version', t.rv(:'c1'), 'cases', '["CARD-01","CARD-02","CARD-03"]'::jsonb)) \g /dev/null
select t.claims('consultant@demo.idh.test');
select public.respond_request(jsonb_build_object('id', :'c1', 'row_version', t.rv(:'c1'), 'decision', 'accept')) \g /dev/null
select t.fails(format($$select public.select_case(jsonb_build_object('id', %L, 'row_version', %s, 'case', 'OTHER-9'))$$, :'c1', t.rv(:'c1')),
  '22023', 'evaluator can only select one of the proposed cases');
select t.ok(public.select_case(jsonb_build_object('id', :'c1', 'row_version', t.rv(:'c1'), 'case', 'CARD-02'))->>'ok' = 'true', 'evaluator selects one proposed case');
select (public.save_draft(jsonb_build_object('id', :'c1', 'row_version', t.rv(:'c1'), 'responses',
  '{"evaluation_type":"summative","scores":{"A.1":8,"A.2":8,"A.3":8,"A.4":8,"A.5":8,"A.6":8,"A.7":8,"A.8":8,"A.9":8,"A.10":9}}'::jsonb)))->'computed'->'sections'->'A'->>'score' as cbd \gset
select t.ok(:'cbd' = '8.10', 'CbD total of 81 divided by 10 = 8.10');

-- ================================================================ reflection (Form 11): resident writes, reviewer ticks components
select t.claims('res1@demo.idh.test');
select (public.save_submission(jsonb_build_object('template_code', 'F11-REFLECT', 'client_token', gen_random_uuid(),
  'requirement_id', t.req('res1@demo.idh.test', 'REFLECT', 2), 'content', '{"title":"Breaking bad news"}'::jsonb)))->>'id' as s1 \gset
select t.fails(format($$select public.submit_submission(jsonb_build_object('id', %L, 'row_version', 1, 'reviewer_id', %L))$$, :'s1',
  t.pid('core@demo.idh.test')), '22023', 'an empty reflection cannot be submitted');
select public.save_submission(jsonb_build_object('id', :'s1', 'row_version', 1, 'content', jsonb_build_object('title', 'Breaking bad news',
  'paper', repeat('I reflected on the family meeting and what I would do differently. ', 3)))) \g /dev/null
select public.submit_submission(jsonb_build_object('id', :'s1', 'row_version', 2, 'reviewer_id', t.pid('core@demo.idh.test'))) \g /dev/null
select t.claims('core@demo.idh.test');
select t.fails(format($$select public.review_submission(jsonb_build_object('id', %L, 'row_version', 3, 'attest', true,
  'review', '{"scores":{"C.I":5}}'::jsonb))$$, :'s1'), '22023', 'reflection review takes no numerical grade');
select t.ok(public.review_submission(jsonb_build_object('id', :'s1', 'row_version', 3, 'attest', true, 'review', jsonb_build_object(
  'choices', jsonb_build_object('C.I', 'CONSISTENTLY observed', 'C.II', 'OCCASIONALLY observed', 'C.III', 'CONSISTENTLY observed',
                                'C.IV', 'CONSISTENTLY observed', 'C.V', 'NOT observed'),
  'text', jsonb_build_object('recommendations', 'Make the plan time-bound.'))))->>'ok' = 'true', 'reviewer marks the five components and gives feedback');
select t.claims('res1@demo.idh.test');
select t.ok((select status from app.requirements where id = t.req('res1@demo.idh.test', 'REFLECT', 2)) = 'completed', 'reviewed reflection completes its requirement');

-- ================================================================ learning contract: Cardiology example (res2)
select t.claims('res2@demo.idh.test');
select (public.open_contract(jsonb_build_object('rotation_id', (select id from app.rotation_assignments where resident_id = t.pid('res2@demo.idh.test') and area_code = 'CARDIO'))))->>'id' as k1 \gset
select public.log_contract_entry(jsonb_build_object('contract_id', :'k1', 'row_key', 'T1.1', 'mark', 'encountered', 'encounter_ref', 'HTN-0' || n, 'encounter_date', '2026-12-0' || n))
  from generate_series(1, 4) n \g /dev/null
select public.log_contract_entry(jsonb_build_object('contract_id', :'k1', 'row_key', 'T1.1', 'mark', 'read_only')) \g /dev/null
select t.fails(format($$select public.log_contract_entry(jsonb_build_object('contract_id', %L, 'row_key', 'T1.1', 'mark', 'encountered', 'encounter_ref', 'HTN-01'))$$, :'k1'),
  'PT409', 'the same case cannot be linked to a row twice');
select t.fails(format($$select public.certify_contract_entries(jsonb_build_object('contract_id', %L, 'entry_ids', '[]'::jsonb))$$, :'k1'),
  'PT403', 'a resident cannot certify their own entries');
select t.claims('consultant@demo.idh.test');
select public.certify_contract_entries(jsonb_build_object('contract_id', :'k1', 'entry_ids',
  (select jsonb_agg(e->>'id') from jsonb_array_elements(public.get_contract(jsonb_build_object('id', :'k1'))->'rows'->'T1.1'->'entries') e
   where e->>'encounter_ref' in ('HTN-01', 'HTN-02', 'HTN-03')))) \g /dev/null
select public.get_contract(jsonb_build_object('id', :'k1')) as kc \gset
select t.ok((:'kc'::jsonb)->'rows'->'T1.1'->>'certified' = '3' and (:'kc'::jsonb)->'rows'->'T1.1'->>'reported' = '4'
            and (:'kc'::jsonb)->'rows'->'T1.1'->>'read_only' = 'true',
            'Secondary hypertension: 4 reported, 3 certified, 1 read-only (shows 3/5 certified; reading is not a case)');
select t.ok((select r->>'recommended_min' from jsonb_array_elements((:'kc'::jsonb)->'blocks') b, jsonb_array_elements(b->'rows') r
             where r->>'key' = 'T1.1') = '5', 'recommended minimum 5 kept as printed (not a mandatory rule)');
select t.ok((:'kc'::jsonb)->'rows'->'T1.2' is null, 'a row with no entries stays unrecorded');
select t.claims('consultant2@demo.idh.test');
select t.fails(format($$select public.get_contract(jsonb_build_object('id', %L))$$, :'k1'), 'PT404', 'an unassigned consultant cannot open the contract');

-- ================================================================ MSF: Form 18 section E and confidentiality
-- about a Training Core faculty member: section E is not offered and cannot be answered
select t.claims('to@demo.idh.test');
select (public.create_msf_campaign(jsonb_build_object('template_code', 'F18-MSF-FAC', 'subject_id', t.pid('core@demo.idh.test'),
  'subject_capacity', 'training_core', 'period_label', 'Q4 2026', 'closes_on', current_date + 14, 'reviewer_id', t.pid('chair@demo.idh.test'))))->>'id' as m1 \gset
select public.invite_msf(jsonb_build_object('campaign_id', :'m1', 'respondents', jsonb_build_array(
  jsonb_build_object('person_id', t.pid('res1@demo.idh.test'), 'group', 'resident'), jsonb_build_object('person_id', t.pid('res2@demo.idh.test'), 'group', 'resident'),
  jsonb_build_object('person_id', t.pid('res3@demo.idh.test'), 'group', 'resident')))) \g /dev/null
select t.claims('res1@demo.idh.test');
select t.ok(not exists (select 1 from jsonb_array_elements((select s->'definition'->'sections' from jsonb_array_elements(public.my_surveys()) s
            where s->>'campaign_id' = :'m1')) x where x->>'key' = 'E'), 'Form 18 about Training Core: section E is not shown');
select t.fails(format($$select public.submit_msf(jsonb_build_object('invitation_id', %L, 'answers', '{"E.1": 4}'::jsonb))$$,
  (select s->>'invitation_id' from jsonb_array_elements(public.my_surveys()) s where s->>'campaign_id' = :'m1')), '22023',
  'Form 18 about Training Core: a section E answer is rejected');
-- about the Training Officer: section E is shown
select t.claims('chair@demo.idh.test');
select (public.create_msf_campaign(jsonb_build_object('template_code', 'F18-MSF-FAC', 'subject_id', t.pid('to@demo.idh.test'),
  'subject_capacity', 'training_officer', 'period_label', 'Q4 2026', 'closes_on', current_date + 14, 'min_group_size', 3,
  'reviewer_id', t.pid('core@demo.idh.test'))))->>'id' as m2 \gset
select public.invite_msf(jsonb_build_object('campaign_id', :'m2', 'respondents', jsonb_build_array(
  jsonb_build_object('person_id', t.pid('res1@demo.idh.test'), 'group', 'resident'), jsonb_build_object('person_id', t.pid('res2@demo.idh.test'), 'group', 'resident'),
  jsonb_build_object('person_id', t.pid('res3@demo.idh.test'), 'group', 'resident'), jsonb_build_object('person_id', t.pid('consultant@demo.idh.test'), 'group', 'consultant')))) \g /dev/null
select t.claims('res1@demo.idh.test');
select t.ok(exists (select 1 from jsonb_array_elements((select s->'definition'->'sections' from jsonb_array_elements(public.my_surveys()) s
            where s->>'campaign_id' = :'m2')) x where x->>'key' = 'E'), 'Form 18 about the Training Officer: section E is shown');
select public.submit_msf(jsonb_build_object('invitation_id', (select s->>'invitation_id' from jsonb_array_elements(public.my_surveys()) s where s->>'campaign_id' = :'m2'),
  'answers', '{"A.1": 5, "A.2": "NA", "E.1": 4}'::jsonb, 'narrative', '{"strengths": "Clear schedules, always posted early."}'::jsonb)) \g /dev/null
select t.fails(format($$select public.submit_msf(jsonb_build_object('invitation_id', %L, 'answers', '{"A.1": 3}'::jsonb))$$,
  (select id from app.msf_invitations where campaign_id = :'m2' and respondent_id = t.pid('res1@demo.idh.test'))), 'PT409',
  'a respondent cannot answer twice');
select t.claims('res2@demo.idh.test');
select public.submit_msf(jsonb_build_object('invitation_id', (select s->>'invitation_id' from jsonb_array_elements(public.my_surveys()) s where s->>'campaign_id' = :'m2'),
  'answers', '{"A.1": 3, "A.2": 4}'::jsonb, 'narrative', '{"improve": "Dr. X in bed 4 complained — identifying detail"}'::jsonb)) \g /dev/null
-- the subject (Training Officer) — in any workspace — cannot see results before release, nor raw rows ever
select t.claims('to@demo.idh.test');
select t.fails(format($$select public.msf_report(jsonb_build_object('campaign_id', %L))$$, :'m2'), 'PT403', 'subject cannot open the report before release');
select t.fails('select * from app.msf_responses', '42501', 'raw MSF responses cannot be read directly by anyone');
select t.ok((select count(*) from app.msf_invitations where campaign_id = :'m2') = 0, 'subject cannot see who was invited');
-- independent reviewer: below the minimum group the report is suppressed
select t.claims('core@demo.idh.test');
select t.ok((public.msf_report(jsonb_build_object('campaign_id', :'m2')))->>'suppressed' = 'true', 'fewer than 3 responses → suppressed');
select t.claims('res3@demo.idh.test');
select public.submit_msf(jsonb_build_object('invitation_id', (select s->>'invitation_id' from jsonb_array_elements(public.my_surveys()) s where s->>'campaign_id' = :'m2'),
  'answers', '{"A.1": 4, "A.2": 2}'::jsonb)) \g /dev/null
select t.claims('core@demo.idh.test');
select public.msf_report(jsonb_build_object('campaign_id', :'m2')) as rep \gset
select t.ok((select (i->>'n_scored')::int = 2 and (i->>'n_na')::int = 1 and (i->>'mean')::numeric = 3.00
             from jsonb_array_elements((:'rep'::jsonb)->'items') i where i->>'key' = 'A.2'), 'N/A is excluded from the denominator and counted separately (A.2: mean of 4 and 2)');
select t.ok((select (i->>'n_missing')::int = 2 from jsonb_array_elements((:'rep'::jsonb)->'items') i where i->>'key' = 'E.1'),
            'unanswered items are counted as missing, never as zero');
select t.ok((select g->>'suppressed' from jsonb_array_elements((:'rep'::jsonb)->'by_group') g where g->>'group' = 'resident') = 'false',
            'groups that reach the minimum are shown');
select t.ok(public.release_msf(jsonb_build_object('campaign_id', :'m2', 'approved_comment_ids',
  (select jsonb_agg(c->>'id') from jsonb_array_elements((:'rep'::jsonb)->'comments') c where c->>'field' = 'strengths')))->>'ok' = 'true',
  'reviewer releases with only non-identifying comments');
select t.claims('to@demo.idh.test');
select public.msf_report(jsonb_build_object('campaign_id', :'m2')) as rel \gset
select t.ok((:'rel'::jsonb)->>'view' = 'released_summary' and jsonb_array_length((:'rel'::jsonb)->'comments') = 1
            and not ((:'rel'::jsonb)::text like '%bed 4%'), 'subject sees only the released summary; the identifying comment is withheld');
select t.ok(not ((:'rel'::jsonb)::text like '%' || t.pid('res1@demo.idh.test')::text || '%'), 'no respondent identity appears in the report');

-- ================================================================ exports and admin separation
select t.claims('consultant@demo.idh.test');
select t.fails($$select public.export_csv('{"kind":"assessments"}')$$, 'PT403', 'a consultant cannot export registers');
select t.claims('res2@demo.idh.test');
select t.ok((select bool_and(line like '%R-0002%') from unnest((string_to_array(public.export_csv('{"kind":"requirements"}')->>'csv', E'\n'))[3:]) line),
            'a resident''s export contains only their own rows');
select t.ok(public.export_csv('{"kind":"requirements"}')->>'filename' like 'UNOFFICIAL-DRAFT_%', 'exports are labelled unofficial drafts');
select t.claims('admin@demo.idh.test');
select t.ok((select count(*) from app.assessments) = 0 and (select count(*) from app.assessment_versions) = 0,
            'account administrator sees no evaluations');
select t.fails($$select public.officer_grid('{}')$$, 'PT403', 'account administrator cannot open the department grid');
select t.fails(format($$select public.admin_grant_role(jsonb_build_object('person_id', %L, 'role', 'training_officer'))$$, t.pid('admin@demo.idh.test')),
  'PT403', 'nobody can grant themselves a role');
select t.claims('to@demo.idh.test');
select t.fails(format($$select public.admin_grant_role(jsonb_build_object('person_id', %L, 'role', 'account_admin'))$$, t.pid('core@demo.idh.test')),
  'PT403', 'the Training Officer cannot create account administrators');
select t.fails($$select public.publish_template('{"code":"F05-MINICEX"}')$$, 'PT409', 'a template with open review flags cannot be published');
reset role;
