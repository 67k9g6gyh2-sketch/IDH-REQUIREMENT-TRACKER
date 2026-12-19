-- To-do lists, notifications that say who and what and resolve themselves, reminders (dedupe, quiet hours,
-- escalation), request expiry, push devices and dispatch, faster learning-contract logging and sign-off order.
\set ON_ERROR_STOP 1
set role authenticated;

-- ================================================================ a request reaches the evaluator by name
select t.claims('res2@demo.idh.test');
select (public.request_assessment(jsonb_build_object('template_code', 'F05-MINICEX', 'evaluator_id', t.pid('consultant@demo.idh.test'),
        'encounter_ref', 'ACT-01', 'client_token', gen_random_uuid())))->>'id' as q1 \gset
select t.claims('consultant@demo.idh.test');
select t.ok(exists (select 1 from jsonb_array_elements(public.my_notifications()) n
                    where n->>'title' = 'Dr. Ben Villanueva (DEMO) requests a Mini-CEX' and n->>'body' like 'EV-%Tap to accept or decline.'),
            'the request notice names the resident and the form');
select t.ok(exists (select 1 from jsonb_array_elements(public.my_actions()->'items') x
                    where x->>'kind' = 'respond' and x->>'link' = '#/evaluate/' || :'q1'),
            'the evaluator''s to-do list has "respond" for the request');
select t.ok((public.my_actions()->>'unread')::int >= 1, 'the unread count includes the request notice');
-- answering resolves the notice and moves the to-do to "finish"
select public.respond_request(jsonb_build_object('id', :'q1', 'row_version', t.rv(:'q1'), 'decision', 'accept')) \g /dev/null
select t.ok(not exists (select 1 from jsonb_array_elements(public.my_notifications()) n
                        where n->>'link' = '#/evaluate/' || :'q1' and n->>'resolved' = 'false'),
            'accepting resolves the request notice (no longer unread)');
select t.ok(exists (select 1 from jsonb_array_elements(public.my_actions()->'items') x where x->>'kind' = 'finish' and x->>'link' = '#/evaluate/' || :'q1')
            and not exists (select 1 from jsonb_array_elements(public.my_actions()->'items') x where x->>'kind' = 'respond' and x->>'link' = '#/evaluate/' || :'q1'),
            'after accepting, the to-do becomes "finish and sign"');
-- sign → resident must acknowledge
select public.sign_assessment(jsonb_build_object('id', :'q1', 'row_version', t.rv(:'q1'), 'attest', true, 'responses',
  (select jsonb_build_object('evaluation_type', 'formative', 'scores', jsonb_object_agg('D' || d || '.' || i, 8),
     'text', (select jsonb_object_agg('D' || n || '.feedback', 'Clear and well organised.') from generate_series(1, 4) n))
   from generate_series(1, 4) d, unnest(array['a', 'b', 'c', 'd']) i))) \g /dev/null
select t.claims('res2@demo.idh.test');
select t.ok(exists (select 1 from jsonb_array_elements(public.my_notifications()) n where n->>'title' = 'Feedback ready: Mini-CEX from Dr. Carlo Reyes (DEMO)'
                    or n->>'title' like 'Feedback ready: Mini-CEX from %'),
            'the resident is told feedback is ready, with the form and the evaluator');
select t.ok(exists (select 1 from jsonb_array_elements(public.my_actions()->'items') x where x->>'kind' = 'acknowledge' and x->>'link' = '#/item/' || :'q1'),
            'the resident''s to-do list has "acknowledge"');
select public.acknowledge(jsonb_build_object('id', :'q1', 'row_version', t.rv(:'q1'))) \g /dev/null
select t.ok(not exists (select 1 from jsonb_array_elements(public.my_actions()->'items') x where x->>'link' = '#/item/' || :'q1')
            and not exists (select 1 from jsonb_array_elements(public.my_notifications()) n where n->>'link' = '#/item/' || :'q1' and n->>'kind' = 'released' and n->>'resolved' = 'false'),
            'acknowledging clears the to-do and resolves the notice');
select t.ok(not exists (select 1 from jsonb_array_elements(public.my_notifications()) n
                        where (n->>'title') ~ '[0-9]+(\.[0-9]+)? ?/ ?10|score|below MPL' or (n->>'body') ~ 'score|below MPL'),
            'notices never carry scores or outcomes');

-- ================================================================ reminders
select t.claims('res3@demo.idh.test');
select (public.request_assessment(jsonb_build_object('template_code', 'F05-MINICEX', 'evaluator_id', t.pid('to@demo.idh.test'),
        'encounter_ref', 'ACT-02', 'client_token', gen_random_uuid())))->>'id' as q2 \gset
reset role;
select app.run_reminders(((current_date + 2) + time '09:00') at time zone 'Asia/Manila') as rem1 \gset
select t.ok(((:'rem1'::jsonb)->>'created')::int >= 1, 'a request unanswered for two days produces a reminder');
select t.ok(exists (select 1 from app.notifications where person_id = t.pid('to@demo.idh.test') and kind = 'reminder' and ref = 'remind:respond'
                    and (title like 'Reminder: Dr. Cora Mendoza (DEMO) requests a Mini-CEX' or title like 'Reminder: % evaluation requests are waiting%')),
            'the evaluator''s reminder says what is waiting');
select app.run_reminders(((current_date + 2) + time '13:00') at time zone 'Asia/Manila') \g /dev/null
select t.ok((select count(*) from app.notifications where person_id = t.pid('to@demo.idh.test') and ref = 'remind:respond'
             and dedupe_key like '%:' || (current_date + 2)) = 1, 'at most one reminder per person, kind and day');
select t.ok((app.run_reminders(((current_date + 2) + time '22:00') at time zone 'Asia/Manila'))->>'skipped' = 'quiet hours',
            'no reminders during quiet hours (after 20:00 Manila)');
select t.ok((app.run_reminders(((current_date + 2) + time '06:30') at time zone 'Asia/Manila'))->>'skipped' = 'quiet hours',
            'no reminders before 07:00 Manila');
select app.run_reminders(((current_date + 3) + time '09:00') at time zone 'Asia/Manila') \g /dev/null
select t.ok((select count(*) from app.notifications where person_id = t.pid('to@demo.idh.test') and ref = 'remind:respond') = 2,
            'the reminder repeats the next day while the request is still unanswered');
select app.run_reminders(((current_date + 4) + time '09:00') at time zone 'Asia/Manila') \g /dev/null
select t.ok(exists (select 1 from app.notifications where person_id = t.pid('to@demo.idh.test') and kind = 'escalation'),
            'the Training Officer gets a digest of requests waiting more than 3 days');
-- answering resolves the reminder
set role authenticated; select t.claims('to@demo.idh.test');
select public.respond_request(jsonb_build_object('id', :'q2', 'row_version', t.rv(:'q2'), 'decision', 'decline', 'reason', 'Test')) \g /dev/null
reset role;
select app.run_reminders(((current_date + 4) + time '13:00') at time zone 'Asia/Manila') \g /dev/null
select t.ok(not exists (select 1 from app.notifications where person_id = t.pid('to@demo.idh.test') and ref = 'remind:respond' and resolved_at is null),
            'once nothing is left to answer, the reminder stops counting as unread');
select t.ok(exists (select 1 from jsonb_array_elements(app.actions_for(t.pid('res3@demo.idh.test'))) x where x->>'kind' = 'reselect'),
            'a declined request asks the resident to choose another evaluator');

-- ================================================================ expiry really happens
set role authenticated; select t.claims('res4@demo.idh.test');
select (public.request_assessment(jsonb_build_object('template_code', 'F05-MINICEX', 'evaluator_id', t.pid('chair@demo.idh.test'),
        'encounter_ref', 'ACT-03', 'client_token', gen_random_uuid())))->>'id' as q3 \gset
reset role;
update app.assessments set due_on = current_date - 30 where id = :'q3';
select app.expire_requests() as ex \gset
select t.ok(((:'ex'::jsonb)->>'expired')::int >= 1 and (select status from app.assessments where id = :'q3') = 'expired',
            'a request past its grace period expires on the nightly run');
select t.ok(exists (select 1 from app.notifications where person_id = t.pid('res4@demo.idh.test') and kind = 'expired' and link = '#/item/' || :'q3'),
            'the resident is told the request expired');
select t.ok(not exists (select 1 from app.notifications where ref = 'assessment:' || :'q3' and kind = 'request' and resolved_at is null),
            'the evaluator''s request notice is resolved by the expiry');

-- ================================================================ push devices and dispatch
set role authenticated; select t.claims('res1@demo.idh.test');
select public.save_push_subscription(jsonb_build_object('endpoint', 'https://push.example.invalid/res1-device',
  'keys', jsonb_build_object('p256dh', repeat('B', 87), 'auth', repeat('a', 22)), 'user_agent', 'test')) \g /dev/null
select t.ok((public.push_config()->>'devices')::int = 1, 'a device registers for alerts');
select t.fails($$select public.push_claim('{"secret":"x"}')$$, '42501', 'a signed-in user cannot claim the push queue');
select public.push_test() \g /dev/null
reset role;
insert into app.local_secrets values ('portfolio_dispatch_secret', 'test-secret'), ('portfolio_vapid_private', 'test-private')
  on conflict (name) do update set secret = excluded.secret;
select t.fails($$select public.push_claim('{"secret":"wrong"}')$$, 'PT403', 'the dispatcher needs the shared secret');
select public.push_claim('{"secret":"test-secret"}') as claim \gset
select t.ok(exists (select 1 from jsonb_array_elements((:'claim'::jsonb)->'messages') m
                    where m->>'endpoint' = 'https://push.example.invalid/res1-device'
                      and m->'payload'->>'title' = 'Alerts are working on this device' and m->'payload' ? 'badge'),
            'a new notice is claimed for the registered device with title, link and badge count');
select t.ok(not exists (select 1 from jsonb_array_elements((:'claim'::jsonb)->'messages') m
                        where (m->'payload') - array['title', 'body', 'url', 'tag', 'badge'] <> '{}'::jsonb),
            'push payloads carry only title, body, link, tag and badge');
select t.ok(jsonb_array_length((public.push_claim('{"secret":"test-secret"}'))->'messages') = 0, 'a notice is pushed once');
select t.ok(not exists (select 1 from app.notifications where push_sent_at is null), 'notices of people without a device are marked handled');
select public.push_report(jsonb_build_object('secret', 'test-secret', 'results', jsonb_build_array(jsonb_build_object(
  'subscription_id', (select id from app.push_subscriptions where endpoint = 'https://push.example.invalid/res1-device'), 'status', 410)))) \g /dev/null
select t.ok((select disabled_at is not null from app.push_subscriptions where endpoint = 'https://push.example.invalid/res1-device'),
            'a device the push service reports gone (410) is switched off');
set role anon;
select public.app_status() as st \gset
reset role;
select t.ok((:'st'::jsonb)->>'ready' = 'true', 'the sign-in page health check works without signing in');

-- ================================================================ learning contract: faster logging
set role authenticated; select t.claims('res1@demo.idh.test');
select (public.open_contract(jsonb_build_object('rotation_id', (select id from app.rotation_assignments where resident_id = t.pid('res1@demo.idh.test') and area_code = 'WARDS'))))->>'id' as k \gset
select public.log_contract_entries(jsonb_build_object('contract_id', :'k', 'row_keys', '["T1.1","T1.3"]'::jsonb)) as l1 \gset
select t.ok((:'l1'::jsonb)->>'logged' = '2' and (:'l1'::jsonb)->>'encounter_ref' = 'C' || to_char(current_date, 'YYMMDD') || '-01',
            'one case logged to two rows at once with a generated case code');
select public.log_contract_entries(jsonb_build_object('contract_id', :'k', 'row_keys', '["T1.1"]'::jsonb)) as l2 \gset
select t.ok((:'l2'::jsonb)->>'encounter_ref' = 'C' || to_char(current_date, 'YYMMDD') || '-02', 'the next blank case gets the next code');
select t.ok((public.log_contract_entries(jsonb_build_object('contract_id', :'k', 'row_keys', '["T1.1","T1.2"]'::jsonb,
            'encounter_ref', 'C' || to_char(current_date, 'YYMMDD') || '-01')))->>'skipped' = '1',
            'a row that already has the case is skipped, the others are logged');
select t.fails(format($$select public.log_contract_entries(jsonb_build_object('contract_id', %L, 'row_keys', '["T1.4"]'::jsonb, 'encounter_ref', 'Juan dela Cruz'))$$, :'k'),
               '22023', 'a case code with spaces (like a name) is refused');
select t.fails(format($$select public.log_contract_entries(jsonb_build_object('contract_id', %L, 'row_keys', '["T1.4"]'::jsonb, 'encounter_date', current_date + 1))$$, :'k'),
               '22023', 'a future date is refused');
select t.fails(format($$select public.log_contract_entries(jsonb_build_object('contract_id', %L, 'row_keys', '["NOPE"]'::jsonb))$$, :'k'),
               '22023', 'an unknown row is refused');
select t.ok((public.log_contract_entries(jsonb_build_object('contract_id', :'k', 'row_keys', '["T1.5"]'::jsonb, 'mark', 'read_only')))->>'encounter_ref' is null,
            'read-only marks carry no case code');
select public.get_contract(jsonb_build_object('id', :'k')) as kc \gset
select t.ok((:'kc'::jsonb)->'progress'->>'entries' = '4' and (:'kc'::jsonb)->'progress'->>'cases' = '2'
            and (:'kc'::jsonb)->>'next_code' = 'C' || to_char(current_date, 'YYMMDD') || '-03',
            'the contract shows entries, distinct cases and the next suggested code');
reset role;
select t.ok((select count(*) from app.notifications where person_id = t.pid('consultant@demo.idh.test') and kind = 'contract'
             and link = '#/contract/' || :'k') = 1, 'the rotation supervisor is told once a day that cases were logged');
set role authenticated; select t.claims('consultant@demo.idh.test');
select t.ok(exists (select 1 from jsonb_array_elements(public.my_actions()->'items') x where x->>'kind' = 'certify' and x->>'title' like 'Certify 4 logged cases%'),
            'the supervisor''s to-do list counts the cases to certify');
select t.ok((public.certify_contract_entries(jsonb_build_object('contract_id', :'k', 'all', true)))->>'certified' = '4',
            'certify all pending entries in one step');
select t.ok(not exists (select 1 from jsonb_array_elements(public.my_actions()->'items') x where x->>'kind' = 'certify' and x->>'link' = '#/contract/' || :'k'),
            'nothing left to certify clears the to-do');
-- sign-off order and who is asked
select t.ok(not exists (select 1 from jsonb_array_elements(public.my_actions()->'items') x where x->>'kind' = 'signoff' and x->>'link' = '#/contract/' || :'k'),
            'the consultant is not asked to sign before the resident');
select t.fails(format($$select public.sign_contract(jsonb_build_object('contract_id', %L, 'stage', 'final', 'slot', 2))$$, :'k'), 'PT409',
               'the final discussion cannot be signed before the initial one');
select t.claims('res1@demo.idh.test');
select t.ok(exists (select 1 from jsonb_array_elements((public.get_contract(jsonb_build_object('id', :'k')))->'open_lines') l
                    where l->>'stage' = 'initial' and l->>'slot' = '1' and l->>'mine' = 'true')
            and exists (select 1 from jsonb_array_elements(public.my_actions()->'items') x where x->>'kind' = 'signoff'),
            'the resident sees their own line as signable and on the to-do list');
select public.sign_contract(jsonb_build_object('contract_id', :'k', 'stage', 'initial', 'slot', 1)) \g /dev/null
select t.claims('consultant@demo.idh.test');
select t.ok(exists (select 1 from jsonb_array_elements(public.my_notifications()) n where n->>'title' like '%is waiting for your initial learning-contract signature')
            and exists (select 1 from jsonb_array_elements(public.my_actions()->'items') x where x->>'kind' = 'signoff' and x->>'link' = '#/contract/' || :'k'),
            'after the resident signs, the consultant is notified and asked to sign');

-- ================================================================ discarding an abandoned "Evaluate now" draft
select (public.start_evaluation(jsonb_build_object('resident_id', t.pid('res1@demo.idh.test'), 'template_code', 'F05-MINICEX',
        'client_token', gen_random_uuid())))->>'id' as dr \gset
select t.ok(exists (select 1 from jsonb_array_elements(public.my_actions()->'items') x where x->>'kind' = 'finish' and x->>'link' = '#/evaluate/' || :'dr'),
            'an unfinished "Evaluate now" draft stays on the evaluator''s to-do list');
select t.claims('res1@demo.idh.test');
select t.fails(format($$select public.discard_draft(jsonb_build_object('id', %L))$$, :'dr'), 'PT409', 'the resident cannot discard the evaluator''s draft');
select t.claims('consultant@demo.idh.test');
select public.discard_draft(jsonb_build_object('id', :'dr')) as dd \gset
select t.ok((:'dd'::jsonb)->>'ok' = 'true'
            and not exists (select 1 from jsonb_array_elements(public.my_actions()->'items') x where x->>'link' = '#/evaluate/' || :'dr'),
            'the evaluator can discard their unsigned draft and it leaves the to-do list');
select t.fails(format($$select public.discard_draft(jsonb_build_object('id', %L))$$, :'q1'), 'PT409', 'a signed evaluation cannot be discarded');

-- ================================================================ resident progress counts "so far"
select t.claims('res1@demo.idh.test');
select t.ok((public.progress_summary(jsonb_build_object('resident_id', t.pid('res1@demo.idh.test')))->'totals'->>'so_far')::int
            >= (public.progress_summary(jsonb_build_object('resident_id', t.pid('res1@demo.idh.test')))->'totals'->>'done')::int,
            'resident progress counts required-so-far like the officer grid');
reset role;
