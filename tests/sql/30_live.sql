-- Live dashboard: time zone, grid "so far" counts, rule order, unresolved rules, activity feed scope, live signals
-- (with a stand-in for Supabase Realtime) and who may listen to which topic.
\set ON_ERROR_STOP 1

-- ---------------------------------------------------------------- stand-in for Supabase Realtime (test database only)
reset role;
create schema if not exists realtime;
create table if not exists realtime.messages (id bigserial primary key, topic text not null, extension text not null,
  event text, payload jsonb, private boolean, inserted_at timestamptz not null default now());
create or replace function realtime.send(payload jsonb, event text, topic text, private boolean default true) returns void
language sql as $$ insert into realtime.messages (topic, extension, event, payload, private) values (topic, 'broadcast', event, payload, private) $$;
create or replace function realtime.topic() returns text language sql stable as $$ select nullif(current_setting('realtime.topic', true), '') $$;
alter table realtime.messages enable row level security;
grant usage on schema realtime to authenticated;
grant select on realtime.messages to authenticated;
grant execute on function realtime.topic() to authenticated;
select t.ok(app.install_live_policy(), 'the listen policy installs where Realtime exists');
set role authenticated;

-- ---------------------------------------------------------------- time zone
select t.ok(current_setting('TimeZone') = 'Asia/Manila', 'dates follow the department time zone (Asia/Manila)');

-- ---------------------------------------------------------------- grid: so-far counts, order, unresolved rules
select t.claims('to@demo.idh.test');
select public.officer_grid('{}') as g \gset
select t.ok((:'g'::jsonb)->'rules'->0->>'code' = 'MINICEX' and (:'g'::jsonb)->'rules'->1->>'code' = 'CBD',
            'grid columns follow the program order (Mini-CEX, CbD, …), not the alphabet');
select t.ok((:'g'::jsonb)->'unresolved_rules' @> '[{"code":"DOPS"},{"code":"SHORTEX"}]',
            'rules still unresolved (DOPS, short exam) are listed, not silently missing');
select t.ok((:'g'::jsonb)->>'generated_at' is not null and (:'g'::jsonb)->>'today' = current_date::text,
            'the grid states when it was generated and which day "today" is');
-- so far = windows opened by today (current month included) + anything completed ahead of time
select t.ok(not exists (
  select 1 from jsonb_array_elements((:'g'::jsonb)->'residents') r, jsonb_each(r->'cells') c
  where (c.value->>'so_far')::int <> (select count(*) from app.requirements q join app.requirement_rules rr on rr.id = q.rule_id
          where q.resident_id = (r->>'id')::uuid and rr.code = c.key
            and ((q.status = 'open' and q.period_start <= current_date) or q.status = 'completed'))
     or (c.value->>'done_so_far')::int <> (c.value->>'done')::int), 'every cell counts required-so-far and completed correctly');
select t.ok(exists (select 1 from jsonb_array_elements((:'g'::jsonb)->'residents') r
                    where r->>'id' = t.pid('res1@demo.idh.test')::text and (r->'cells'->'REFLECT'->>'done_so_far')::int = 1
                      and (r->'cells'->'REFLECT'->>'so_far')::int >= 1),
            'work completed ahead of its window shows as done so far (no more 0/0 next to 1/n for the year)');
select t.ok(not exists (select 1 from jsonb_array_elements((:'g'::jsonb)->'residents') r, jsonb_each(r->'cells') c
                        where (c.value->>'done_so_far')::int > (c.value->>'so_far')::int),
            'completed so far never exceeds required so far');

-- ---------------------------------------------------------------- activity feed
select public.officer_activity('{}') as act \gset
select t.ok(jsonb_array_length(:'act'::jsonb) > 0
            and exists (select 1 from jsonb_array_elements(:'act'::jsonb) x where x->>'action' = 'signed' and x->>'actor' is not null),
            'Training Officer sees recent activity with who did what');
select t.ok(not exists (select 1 from jsonb_array_elements(:'act'::jsonb) x
                        where x ?| array['note', 'reason', 'scores', 'responses', 'feedback', 'content', 'answers', 'encounter_ref']),
            'activity carries no notes, reasons, scores, feedback or case references');
select t.ok((select bool_and((x->>'at')::timestamptz >= coalesce((y->>'at')::timestamptz, '-infinity'))
             from jsonb_array_elements(:'act'::jsonb) with ordinality a(x, n)
             left join jsonb_array_elements(:'act'::jsonb) with ordinality b(y, m) on m = n + 1), 'activity is newest first');
select t.claims('core@demo.idh.test');
select t.ok(not exists (select 1 from jsonb_array_elements(public.officer_activity('{}')) x
                        where x->>'resident_id' not in (t.pid('res1@demo.idh.test')::text, t.pid('res2@demo.idh.test')::text)),
            'Training Core sees activity of their assigned residents only');
select t.claims('res1@demo.idh.test');
select t.fails($$select public.officer_activity('{}')$$, 'PT403', 'a resident cannot open the activity feed');
select t.claims('admin@demo.idh.test');
select t.fails($$select public.officer_activity('{}')$$, 'PT403', 'the account administrator cannot open the activity feed');

-- ---------------------------------------------------------------- live signals
reset role; truncate realtime.messages; set role authenticated;
select t.claims('res2@demo.idh.test');
select (public.request_assessment(jsonb_build_object('template_code', 'F05-MINICEX', 'evaluator_id', t.pid('consultant@demo.idh.test'),
        'encounter_ref', 'LIVE-01', 'client_token', gen_random_uuid())))->>'id' as l1 \gset
reset role;
select t.ok(exists (select 1 from realtime.messages where topic = 'dept' and payload->>'resident_id' = t.pid('res2@demo.idh.test')::text),
            'a new request signals the department topic');
select t.ok(exists (select 1 from realtime.messages where topic = 'person:' || t.pid('consultant@demo.idh.test')),
            'a new request signals the evaluator personally (queue and bell update live)');
select t.ok(exists (select 1 from realtime.messages where topic = 'person:' || t.pid('res2@demo.idh.test')),
            'a new request signals the resident personally');
select t.ok(not exists (select 1 from realtime.messages where payload::text like '%LIVE-01%' or payload ?| array['status', 'scores', 'title']),
            'signals carry no record content (no codes, status, scores or titles)');
select t.ok((select bool_and(private) from realtime.messages), 'every signal is sent on a private channel');
select t.ok((select count(*) from realtime.messages) = (select count(distinct (topic, event, payload::text)) from realtime.messages),
            'one signal per topic and kind in a transaction (no duplicates)');
-- bulk: touching every requirement row in one statement sends a handful of signals, not one per row
truncate realtime.messages;
update app.requirements set status = status;
select t.ok((select count(*) from app.requirements) > 100
            and (select count(*) from realtime.messages) <= 2 * (select count(distinct resident_id) from app.requirements),
            'a bulk change of 100+ rows sends one signal per resident and topic, not one per row');
-- MSF: a response never signals the person being rated
truncate realtime.messages;
set role authenticated; select t.claims('res2@demo.idh.test');
select public.submit_msf(jsonb_build_object('invitation_id', (select s->>'invitation_id' from jsonb_array_elements(public.my_surveys()) s limit 1),
        'answers', '{"A.1": 4}'::jsonb)) \g /dev/null
reset role;
select t.ok(exists (select 1 from realtime.messages where topic = 'person:' || t.pid('res2@demo.idh.test')),
            'the respondent''s own survey list is signalled');
select t.ok(not exists (select 1 from realtime.messages m join app.msf_campaigns c on m.topic = 'person:' || c.subject_id
                        join app.msf_invitations i on i.campaign_id = c.id and i.respondent_id = t.pid('res2@demo.idh.test')),
            'an MSF response sends no signal to the person being rated');
-- a write still succeeds when Realtime fails
create or replace function realtime.send(payload jsonb, event text, topic text, private boolean default true) returns void
language plpgsql as $$ begin raise exception 'realtime down'; end $$;
set role authenticated; select t.claims('res2@demo.idh.test');
select t.ok(public.cancel_request(jsonb_build_object('id', :'l1', 'row_version', t.rv(:'l1'), 'reason', 'Test')) is not null,
            'a write still succeeds when the live channel fails');
reset role;
create or replace function realtime.send(payload jsonb, event text, topic text, private boolean default true) returns void
language sql as $$ insert into realtime.messages (topic, extension, event, payload, private) values (topic, 'broadcast', event, payload, private) $$;

-- ---------------------------------------------------------------- who may listen (RLS on realtime.messages)
insert into realtime.messages (topic, extension, event, payload, private)
values ('dept', 'broadcast', 'change', '{}', true), ('person:' || t.pid('res1@demo.idh.test'), 'broadcast', 'change', '{}', true),
       ('person:' || t.pid('res2@demo.idh.test'), 'broadcast', 'change', '{}', true);
create or replace function pg_temp.can_listen(p_email text, p_topic text) returns boolean language plpgsql as $$
declare n int;
begin
  perform t.claims(p_email); perform set_config('realtime.topic', p_topic, false);
  set local role authenticated;
  select count(*) into n from realtime.messages where topic = p_topic;
  reset role;
  return n > 0;
end $$;
begin;
select t.ok(pg_temp.can_listen('to@demo.idh.test', 'dept'), 'Training Officer may listen to the department topic');
select t.ok(pg_temp.can_listen('core@demo.idh.test', 'dept'), 'Training Core may listen to the department topic');
select t.ok(not pg_temp.can_listen('res1@demo.idh.test', 'dept'), 'a resident may not listen to the department topic');
select t.ok(not pg_temp.can_listen('consultant@demo.idh.test', 'dept'), 'a consultant may not listen to the department topic');
select t.ok(not pg_temp.can_listen('admin@demo.idh.test', 'dept'), 'the account administrator may not listen to the department topic');
select t.ok(pg_temp.can_listen('res1@demo.idh.test', 'person:' || t.pid('res1@demo.idh.test')), 'a person may listen to their own topic');
select t.ok(not pg_temp.can_listen('res1@demo.idh.test', 'person:' || t.pid('res2@demo.idh.test')), 'a person may not listen to someone else''s topic');
select t.ok(not pg_temp.can_listen('to@demo.idh.test', 'person:' || t.pid('res2@demo.idh.test')), 'even the Training Officer may not listen to a resident''s own topic');
commit;
