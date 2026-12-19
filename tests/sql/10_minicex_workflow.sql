-- Vertical slice: resident request → consultant Mini-CEX → signature → release → acknowledgement → officer grid.
\set ON_ERROR_STOP 1
set role authenticated;

-- ---------------------------------------------------------------- resident requests a Mini-CEX
select t.claims('res1@demo.idh.test');
select t.ok((public.whoami()->'resident'->>'year_level')::int = 1, 'resident sees own profile and year level');
select t.ok(jsonb_array_length(public.eligible_evaluators('{}')) >= 1
            and public.eligible_evaluators('{}') @> jsonb_build_array(jsonb_build_object('id', t.pid('consultant@demo.idh.test'))),
            'eligible evaluators include the rotation supervisor');
select t.ok(not public.eligible_evaluators('{}') @> jsonb_build_array(jsonb_build_object('id', t.pid('consultant2@demo.idh.test'))),
            'an unassigned consultant is not offered');
select gen_random_uuid() as tok \gset
select (public.request_assessment(jsonb_build_object('requirement_id', t.req('res1@demo.idh.test', 'MINICEX', 1),
          'evaluator_id', t.pid('consultant@demo.idh.test'), 'encounter_ref', 'W-2612-A7', 'client_token', :'tok')))->>'id' as a1 \gset
-- the same tap sent twice returns the same request
select t.ok((public.request_assessment(jsonb_build_object('requirement_id', t.req('res1@demo.idh.test', 'MINICEX', 1),
          'evaluator_id', t.pid('consultant@demo.idh.test'), 'encounter_ref', 'W-2612-A7', 'client_token', :'tok')))->>'id' = :'a1',
          'duplicate submission returns the existing request');
select t.fails(format($$select public.request_assessment(jsonb_build_object('requirement_id', %L, 'evaluator_id', %L,
          'encounter_ref', 'W-2612-A8', 'client_token', gen_random_uuid()))$$,
          t.req('res1@demo.idh.test', 'MINICEX', 1), t.pid('consultant@demo.idh.test')), 'PT409',
          'second open request for the same requirement and evaluator is rejected');
select t.fails(format($$select public.request_assessment(jsonb_build_object('template_code', 'F05-MINICEX', 'evaluator_id', %L,
          'client_token', gen_random_uuid()))$$, t.pid('consultant2@demo.idh.test')), 'PT403',
          'requesting an unassigned consultant is denied');
select t.fails($$select public.request_assessment(jsonb_build_object('template_code', 'F05-MINICEX', 'evaluator_id', null,
          'encounter_ref', 'Juan Dela Cruz chart 123', 'client_token', gen_random_uuid()))$$, 'PT403',
          'no evaluator → denied before anything is stored');
select t.ok((public.resident_home()->'items') @> jsonb_build_array(jsonb_build_object('id', :'a1', 'next_actor', 'evaluator')),
            'resident home shows the request as waiting for the evaluator');

-- ---------------------------------------------------------------- isolation between residents
select t.claims('res2@demo.idh.test');
select t.fails(format($$select public.get_assessment(jsonb_build_object('id', %L))$$, :'a1'), 'PT404',
               'another resident cannot open the request by id');
select t.fails(format($$select public.resident_home(jsonb_build_object('resident_id', %L))$$, t.pid('res1@demo.idh.test')),
               'PT403', 'another resident cannot load the portfolio by id');
select t.ok((select count(*) from app.assessments where resident_id = t.pid('res1@demo.idh.test')) = 0,
            'direct table read returns no rows of another resident');
select t.ok((select count(*) from app.requirements where resident_id = t.pid('res1@demo.idh.test')) = 0,
            'requirements of another resident are invisible');
select t.fails($$update app.assessments set status = 'acknowledged'$$, '42501', 'direct writes to tables are refused');

-- ---------------------------------------------------------------- unassigned consultant
select t.claims('consultant2@demo.idh.test');
select t.fails(format($$select public.get_assessment(jsonb_build_object('id', %L))$$, :'a1'), 'PT404',
               'unassigned consultant cannot open the request');
select t.fails(format($$select public.start_evaluation(jsonb_build_object('resident_id', %L, 'template_code', 'F05-MINICEX',
          'client_token', gen_random_uuid()))$$, t.pid('res1@demo.idh.test')), 'PT403',
          'unassigned consultant cannot start an evaluation');

-- ---------------------------------------------------------------- evaluator accepts, saves privately, signs
select t.claims('consultant@demo.idh.test');
select t.ok((public.evaluator_queue()->'pending') @> jsonb_build_array(jsonb_build_object('id', :'a1')),
            'request appears in the consultant''s pending queue');
select t.ok((public.respond_request(jsonb_build_object('id', :'a1', 'row_version', t.rv(:'a1'), 'decision', 'accept')))->>'ok' = 'true',
            'consultant accepts');
select t.rv(:'a1') as rv \gset
-- domain 1 complete (7,8,9,8), domain 2 partly scored
select (public.save_draft(jsonb_build_object('id', :'a1', 'row_version', :rv, 'responses', jsonb_build_object(
   'evaluation_type', 'formative',
   'scores', jsonb_build_object('D1.a', 7, 'D1.b', 8, 'D1.c', 9, 'D1.d', 8, 'D2.a', 9, 'D2.b', 6),
   'text', jsonb_build_object('D1.feedback', 'Good patient-centred interview.')))))->'computed' as comp \gset
select t.ok((:'comp'::jsonb)->'sections'->'D1'->>'score' = '8.00', 'Mini-CEX 7, 8, 9, 8 gives 8.0');
select t.ok(((:'comp'::jsonb)->'sections'->'D2'->>'complete')::boolean = false
            and (:'comp'::jsonb)->'sections'->'D2'->'score' = 'null'::jsonb, 'an incomplete domain stays incomplete (no score)');
select t.ok(not ((:'comp'::jsonb) ? 'overall') and not ((:'comp'::jsonb) ? 'composite'), 'no invented composite score');
-- the resident cannot see the private draft
select t.claims('res1@demo.idh.test');
select t.ok(public.get_assessment(jsonb_build_object('id', :'a1'))->'draft' = 'null'::jsonb, 'resident cannot see the evaluator''s draft');
select t.ok((select count(*) from app.assessment_drafts) = 0, 'draft table is invisible to the resident');
select t.fails(format($$select public.sign_assessment(jsonb_build_object('id', %L, 'row_version', %s, 'attest', true))$$, :'a1', :rv + 1),
               'PT403', 'resident cannot sign the evaluator''s part');
-- concurrent edit: a second device holding the old version is refused
select t.claims('consultant@demo.idh.test');
select t.fails(format($$select public.save_draft(jsonb_build_object('id', %L, 'row_version', %s, 'responses', '{}'::jsonb))$$, :'a1', :rv),
               'PT409', 'stale row version (concurrent edit) is rejected');
select t.fails(format($$select public.save_draft(jsonb_build_object('id', %L, 'row_version', %s, 'responses',
          '{"scores": {"D1.a": 11}}'::jsonb))$$, :'a1', t.rv(:'a1')), '22023', 'out-of-range score rejected by the server');
select t.fails(format($$select public.save_draft(jsonb_build_object('id', %L, 'row_version', %s, 'responses',
          '{"scores": {"D9.z": 5}}'::jsonb))$$, :'a1', t.rv(:'a1')), '22023', 'unknown item rejected by the server');
-- complete all four domains and sign
select (public.sign_assessment(jsonb_build_object('id', :'a1', 'row_version', t.rv(:'a1'), 'attest', true, 'responses', jsonb_build_object(
   'evaluation_type', 'formative',
   'scores', jsonb_build_object('D1.a', 7, 'D1.b', 8, 'D1.c', 9, 'D1.d', 8, 'D2.a', 9, 'D2.b', 6, 'D2.c', 7, 'D2.d', 8,
                                'D3.a', 8, 'D3.b', 8, 'D3.c', 8, 'D3.d', 8, 'D4.a', 6, 'D4.b', 6, 'D4.c', 7, 'D4.d', 6),
   'text', jsonb_build_object('D1.feedback', 'Good patient-centred interview.', 'D2.feedback', 'Systematic exam.',
                              'D3.feedback', 'Sound reasoning.', 'D4.feedback', 'Practise consent discussions.'),
   'next_step', 'Observe two consent discussions this week.')))) as signed \gset
select t.ok((:'signed'::jsonb)->>'status' = 'released', 'signing releases the feedback (release policy: on sign)');
select t.ok((:'signed'::jsonb)->'computed'->'sections'->'D4'->>'score' = '6.25', 'domain 4: (6+6+7+6)/4 = 6.25');
select t.ok((:'signed'::jsonb)->'computed'->>'outcome' = 'below_mpl', 'a domain below 7 marks the attempt below MPL');
select t.fails(format($$select public.save_draft(jsonb_build_object('id', %L, 'row_version', %s, 'responses', '{}'::jsonb))$$,
               :'a1', t.rv(:'a1')), 'PT409', 'a signed record is locked');
select t.fails(format($$select public.sign_assessment(jsonb_build_object('id', %L, 'row_version', %s, 'attest', true))$$,
               :'a1', t.rv(:'a1')), 'PT409', 'a signed record cannot be signed again');

-- ---------------------------------------------------------------- resident sees feedback and acknowledges
select t.claims('res1@demo.idh.test');
select public.get_assessment(jsonb_build_object('id', :'a1')) as view \gset
select t.ok(jsonb_array_length((:'view'::jsonb)->'versions') = 1 and (:'view'::jsonb)->'versions'->0->'responses'->'text'->>'D4.feedback' is not null,
            'released feedback is visible to the resident');
select t.ok((:'view'::jsonb)->'can'->>'acknowledge' = 'true', 'resident is asked to acknowledge');
select t.ok((public.resident_home()->'items') @> jsonb_build_array(jsonb_build_object('id', :'a1', 'action', 'Acknowledge feedback')),
            'home shows one clear next action');
select t.ok(public.acknowledge(jsonb_build_object('id', :'a1', 'row_version', t.rv(:'a1')))->>'ok' = 'true', 'resident acknowledges receipt');
select t.ok((select status from app.requirements where id = t.req('res1@demo.idh.test', 'MINICEX', 1)) = 'completed',
            'requirement completes only after acknowledgement');
select t.ok((public.resident_home()->'reassessments') @> jsonb_build_array(jsonb_build_object('id', :'a1')),
            'reassessment is indicated after a below-MPL attempt');
select t.ok((public.progress_summary(jsonb_build_object('resident_id', t.pid('res1@demo.idh.test')))->'totals'->>'done')::int = 1,
            'progress shows 1 completed with a visible denominator');

-- ---------------------------------------------------------------- officer dashboard reflects it
select t.claims('to@demo.idh.test');
select public.officer_grid('{}') as grid \gset
select t.ok(exists (select 1 from jsonb_array_elements((:'grid'::jsonb)->'residents') r
                    where r->>'id' = t.pid('res1@demo.idh.test')::text and (r->'cells'->'MINICEX'->>'done')::int = 1
                      and (r->'cells'->'MINICEX'->>'year')::int = 12),
            'officer grid shows Mini-CEX 1 done of 12 for the year');
select t.ok((public.officer_cell(jsonb_build_object('resident_id', t.pid('res1@demo.idh.test'), 'rule_code', 'MINICEX')))->0->'attempts'->0->>'request_code' is not null,
            'drill-down reaches the named evaluation');

-- ---------------------------------------------------------------- corrections create a new signed version
select t.ok(public.reopen_assessment(jsonb_build_object('id', :'a1', 'row_version', t.rv(:'a1'), 'reason', 'Domain 4 item c mis-entered'))->>'ok' = 'true',
            'Training Officer reopens with a reason');
select t.ok((select status from app.requirements where id = t.req('res1@demo.idh.test', 'MINICEX', 1)) = 'open',
            'credit is withdrawn while the record is reopened');
select t.claims('consultant@demo.idh.test');
select t.ok((public.sign_assessment(jsonb_build_object('id', :'a1', 'row_version', t.rv(:'a1'), 'attest', true)))->>'version' = '2',
            'evaluator re-signs as version 2');
reset role;
select t.ok((select count(*) from app.assessment_versions where assessment_id = :'a1') = 2
            and (select correction_reason from app.assessment_versions where assessment_id = :'a1' and version = 2) is not null,
            'version 1 is kept unchanged and version 2 carries the correction reason');
