-- Signed, released and acknowledged records of every printable form (fictional), for the print-on-form test.
-- Uses res4 (ER rotation) evaluated by the Chair, so it does not disturb the other browser suites.
-- Prints "<template>|<record id>" lines. Uses only the public API, acting as the demo users.
\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
create or replace function pg_temp.as_user(p_email text) returns void language sql security definer as $$
  select set_config('request.jwt.claims', json_build_object('sub', (select id from auth.users where email = p_email), 'role', 'authenticated')::text, false)
$$;
create or replace function pg_temp.pid(p_email text) returns uuid language sql security definer as $$ select id from app.people where email = p_email $$;
create or replace function pg_temp.rv(p uuid) returns int language sql security definer as $$ select row_version from app.assessments where id = p $$;
create or replace function pg_temp.n(p_prefix text, p_from int, p_to int, p_val int) returns jsonb language sql as $$
  select jsonb_object_agg(p_prefix || n, p_val + (n % 3)) from generate_series(p_from, p_to) n $$;
create temp table out (code text, id uuid) on commit preserve rows;
grant all on out to authenticated;

-- one evaluator-signed form: start as consultant, sign, then acknowledge as res2
create or replace function pg_temp.make(p_code text, p_resp jsonb, p_skill text default null) returns uuid language plpgsql as $$
declare a uuid;
begin
  perform pg_temp.as_user('chair@demo.idh.test');
  a := (public.start_evaluation(jsonb_build_object('resident_id', pg_temp.pid('res4@demo.idh.test'), 'template_code', p_code,
        'encounter_ref', 'PRINT-' || left(p_code, 3), 'skill_key', p_skill, 'client_token', gen_random_uuid())))->>'id';
  perform public.sign_assessment(jsonb_build_object('id', a, 'row_version', pg_temp.rv(a), 'attest', true, 'responses', p_resp));
  perform pg_temp.as_user('res4@demo.idh.test');
  perform public.acknowledge(jsonb_build_object('id', a, 'row_version', pg_temp.rv(a)));
  insert into out values (p_code || coalesce('-' || p_skill, ''), a);
  return a;
end $$;

set role authenticated;
select pg_temp.make('F05-MINICEX', jsonb_build_object('evaluation_type', 'formative',
  'scores', '{"D1.a":7,"D1.b":8,"D1.c":9,"D1.d":8,"D2.a":8,"D2.b":8,"D2.c":7,"D2.d":7,"D3.a":9,"D3.b":8,"D3.c":8,"D3.d":9,"D4.a":7,"D4.b":7,"D4.c":8,"D4.d":8}'::jsonb,
  'text', '{"D1.feedback":"Good patient-centred opening; summarise before moving on.","D2.feedback":"Systematic examination; mind the patient''s privacy.","D3.feedback":"Sound differentials with clear reasoning.","D4.feedback":"Practise explaining prognosis in plain language."}'::jsonb,
  'next_step', 'Present one case at the next CMC.')) \g /dev/null
select pg_temp.make('F06-CBD', jsonb_build_object('evaluation_type', 'summative', 'scores', pg_temp.n('A.', 1, 10, 7),
  'text', '{"A.1.feedback":"Concise.","A.3.feedback":"Justify each test.","overall_feedback":"Well-organised discussion; strengthen discharge advice."}'::jsonb)) \g /dev/null
select pg_temp.make('F04-CONF', jsonb_build_object('evaluation_type', 'summative', 'scores', pg_temp.n('A.', 1, 10, 7),
  'text', '{"topic":"Grand Rounds: Infective endocarditis","overall_feedback":"Clear concept map; keep to one hour."}'::jsonb)) \g /dev/null
select pg_temp.make('F10-OMT', jsonb_build_object('text', '{"background":"58/M, 3 days fever and dyspnoea.","working_dx":"CAP-MR","commitment":"Community-acquired pneumonia, moderate risk.","evidence":"Crackles right base, CXR infiltrate, RR 26.","principles":"Assess severity with CURB-65 before choosing the site of care.","reinforce":"Specifically, you did well on the focused chest exam.","correct":"Next time, document the oxygen saturation trend."}'::jsonb)) \g /dev/null
select pg_temp.make('F03-ORAL', jsonb_build_object('scores', '{"I.2":7,"I.3":8,"II.1":8,"III.1":7,"IV.1":8,"V.1":9,"VI.1":8,"VII.1":7}'::jsonb,
  'text', '{"topic_area":"Acute kidney injury","I.1.line1":"Pre-renal AKI from volume loss","I.2.line1":"Oliguria","I.2.line2":"Rising creatinine","I.3.line1":"ATN","performed_well":"Diagnostic approach","needs_improvement":"Prognosis"}'::jsonb,
  'agree', '{"I.2.line1":"Agree","I.2.line2":"Agree","I.3.line1":"Disagree"}'::jsonb)) \g /dev/null
-- DOPS: four teaching steps, then a summative unassisted NGT insertion; and a formative desirable skill
select pg_temp.as_user('chair@demo.idh.test') \g /dev/null
select public.record_dops_teaching(jsonb_build_object('resident_id', pg_temp.pid('res4@demo.idh.test'), 'skill_key', 'M1', 'step', s)) from generate_series(1, 4) s \g /dev/null
select pg_temp.make('F07-DOPS', jsonb_build_object('evaluation_type', 'summative', 'assistance', 'without_assist',
  'scores', pg_temp.n('M1.', 1, 8, 7) || pg_temp.n('M1.G', 1, 10, 7), 'text', '{"M1.1.feedback":"Complete set-up.","feedback":"Competent and safe."}'::jsonb), 'M1') \g /dev/null
select pg_temp.make('F07-DOPS', jsonb_build_object('evaluation_type', 'formative', 'assistance', 'with_assist',
  'scores', pg_temp.n('D2.', 1, 10, 6), 'text', '{"feedback":"Repeat under supervision."}'::jsonb), 'D2') \g /dev/null
-- Self-assessment reviewed by Training Core (core is res2's mentor)
select pg_temp.as_user('res4@demo.idh.test') \g /dev/null
create or replace function pg_temp.self() returns uuid language plpgsql as $$
declare s uuid; sc jsonb;
begin
  select jsonb_object_agg(i.key, 1 + (abs(hashtext(i.key)) % 5)) into sc
    from app.score_items((select definition from app.template_versions where template_code = 'F09-SELF')) i;
  s := (public.save_submission(jsonb_build_object('template_code', 'F09-SELF', 'client_token', gen_random_uuid(),
        'content', jsonb_build_object('scores', sc, 'text', '{"sum_up":"Steady month on the cardiology service.","compare":"Better time management than in Wards.","improve":"Read more on arrhythmias."}'::jsonb))))->>'id';
  perform public.submit_submission(jsonb_build_object('id', s, 'row_version', 1, 'reviewer_id', pg_temp.pid('chair@demo.idh.test')));
  perform pg_temp.as_user('chair@demo.idh.test');
  perform public.review_submission(jsonb_build_object('id', s, 'row_version', 2, 'attest', true, 'review', '{"text":{"tcf_feedback":"Discussed; agreed reading plan."}}'::jsonb));
  insert into out values ('F09-SELF', s);
  return s;
end $$;
select pg_temp.self() \g /dev/null
select pg_temp.as_user('res4@demo.idh.test') \g /dev/null
create or replace function pg_temp.reflect() returns uuid language plpgsql as $$
declare s uuid;
begin
  s := (public.save_submission(jsonb_build_object('template_code', 'F11-REFLECT', 'client_token', gen_random_uuid(),
        'content', jsonb_build_object('title', 'A difficult family meeting', 'paper', repeat('I led a family meeting about goals of care and learned to pause and listen. ', 4)))))->>'id';
  perform public.submit_submission(jsonb_build_object('id', s, 'row_version', 1, 'reviewer_id', pg_temp.pid('chair@demo.idh.test')));
  perform pg_temp.as_user('chair@demo.idh.test');
  perform public.review_submission(jsonb_build_object('id', s, 'row_version', 2, 'attest', true, 'review', jsonb_build_object(
    'choices', '{"C.I":"CONSISTENTLY observed","C.II":"OCCASIONALLY observed","C.III":"CONSISTENTLY observed","C.IV":"CONSISTENTLY observed","C.V":"NOT observed"}'::jsonb,
    'text', '{"clearly_stated":"Yes, clearly.","recommendations":"Make the plan time-bound."}'::jsonb)));
  insert into out values ('F11-REFLECT', s);
  return s;
end $$;
select pg_temp.reflect() \g /dev/null
-- learning contract (Emergency Room): 4 encounters + 1 read-only on fever, 3 certified, initial sign-off
create or replace function pg_temp.contract() returns uuid language plpgsql as $$
declare k uuid; ids jsonb;
begin
  perform pg_temp.as_user('res4@demo.idh.test');
  k := (public.open_contract(jsonb_build_object('rotation_id', (select id from app.rotation_assignments where resident_id = pg_temp.pid('res4@demo.idh.test') and area_code = 'ER'))))->>'id';
  perform public.log_contract_entry(jsonb_build_object('contract_id', k, 'row_key', 'T1.1', 'mark', 'encountered', 'encounter_ref', 'HTN-0' || n)) from generate_series(1, 4) n;
  perform public.log_contract_entry(jsonb_build_object('contract_id', k, 'row_key', 'T1.1', 'mark', 'read_only'));
  perform public.log_contract_entry(jsonb_build_object('contract_id', k, 'row_key', 'T2.1', 'mark', 'no_idea'));
  perform public.update_contract_goals(jsonb_build_object('contract_id', k, 'additional_goals', 'Point-of-care ultrasound; interpreting Holter results.'));
  perform public.sign_contract(jsonb_build_object('contract_id', k, 'stage', 'initial', 'slot', 1));
  perform pg_temp.as_user('chair@demo.idh.test');
  select jsonb_agg(e->>'id') into ids from jsonb_array_elements(public.get_contract(jsonb_build_object('id', k))->'rows'->'T1.1'->'entries') e
   where e->>'encounter_ref' in ('HTN-01', 'HTN-02', 'HTN-03');
  perform public.certify_contract_entries(jsonb_build_object('contract_id', k, 'entry_ids', ids));
  perform public.sign_contract(jsonb_build_object('contract_id', k, 'stage', 'initial', 'slot', 2));
  perform public.sign_contract(jsonb_build_object('contract_id', k, 'stage', 'initial', 'slot', 3));
  insert into out values ('LC-ER', k);
  return k;
end $$;
select pg_temp.contract() \g /dev/null
reset role;
select code || '|' || id from out order by code;
