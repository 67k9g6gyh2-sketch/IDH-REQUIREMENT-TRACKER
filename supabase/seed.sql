-- DEMO SEED — fictional people only. Never load into a database that holds real residents.
-- Every account uses the password shown in README (demo only).
do $$
declare
  pw text := 'Demo-Portfolio-2027!';
  hosted boolean := exists (select 1 from information_schema.columns where table_schema = 'auth' and table_name = 'users' and column_name = 'instance_id');
  e text; uid uuid;
begin
  foreach e in array array['admin','to','core','consultant','consultant2','chair','res1','res2','res3','res4'] loop
    uid := gen_random_uuid();
    insert into app.people (email, full_name, display_title, invited_at)
    values (e || '@demo.idh.test',
      case e when 'admin' then 'Demo Account Admin' when 'to' then 'Dr. Tala Ocampo (DEMO)' when 'core' then 'Dr. Carlo Reyes (DEMO)'
             when 'consultant' then 'Dr. Mina Santos (DEMO)' when 'consultant2' then 'Dr. Paolo Lim (DEMO)'
             when 'chair' then 'Dr. Celia Javier (DEMO)' when 'res1' then 'Dr. Ana Dela Cruz (DEMO)'
             when 'res2' then 'Dr. Ben Villanueva (DEMO)' when 'res3' then 'Dr. Cora Mendoza (DEMO)' else 'Dr. Dino Herrera (DEMO)' end,
      case when e like 'res%' then 'Resident' when e = 'admin' then 'Accounts' else 'Consultant' end, now());
    if hosted then
      execute $q$insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
          raw_app_meta_data, raw_user_meta_data, created_at, updated_at, confirmation_token, recovery_token,
          email_change_token_new, email_change)
        values ('00000000-0000-0000-0000-000000000000', $1, 'authenticated', 'authenticated', $2,
          extensions.crypt($3, extensions.gen_salt('bf')), now(), '{"provider":"email","providers":["email"]}', '{}',
          now(), now(), '', '', '', '')$q$ using uid, e || '@demo.idh.test', pw;
      execute $q$insert into auth.identities (id, user_id, provider_id, identity_data, provider, last_sign_in_at, created_at, updated_at)
        values (gen_random_uuid(), $1, $1::text, jsonb_build_object('sub', $1::text, 'email', $2), 'email', now(), now(), now())$q$
        using uid, e || '@demo.idh.test';
    else
      insert into auth.users (id, email, encrypted_password, email_confirmed_at)
      values (uid, e || '@demo.idh.test', extensions.crypt(pw, extensions.gen_salt('bf')), now());
    end if;
  end loop;
end $$;

do $$
declare
  p record; ay uuid := '00000000-0000-4000-8000-0000000000a1'; admin uuid; tofc uuid; core uuid; cons uuid; cons2 uuid; chair uuid;
  r1 uuid; r2 uuid; r3 uuid; r4 uuid; s date := '2026-12-01';
begin
  select id into admin from app.people where email = 'admin@demo.idh.test';
  select id into tofc from app.people where email = 'to@demo.idh.test';
  select id into core from app.people where email = 'core@demo.idh.test';
  select id into cons from app.people where email = 'consultant@demo.idh.test';
  select id into cons2 from app.people where email = 'consultant2@demo.idh.test';
  select id into chair from app.people where email = 'chair@demo.idh.test';
  select id into r1 from app.people where email = 'res1@demo.idh.test';
  select id into r2 from app.people where email = 'res2@demo.idh.test';
  select id into r3 from app.people where email = 'res3@demo.idh.test';
  select id into r4 from app.people where email = 'res4@demo.idh.test';

  insert into app.academic_years (id, label, starts_on, ends_on) values (ay, 'Demo AY 2026–2027', s, '2027-11-30');

  -- roles (granted by someone other than the holder)
  insert into app.role_assignments (person_id, role, granted_by, reason, starts_on)
  select x.person_id, x.role::app.app_role, x.granted_by, x.reason, s from (values
    (admin, 'account_admin', tofc, 'demo'), (tofc, 'training_officer', admin, 'demo'), (tofc, 'consultant', admin, 'demo'),
    (core, 'training_core', tofc, 'demo'), (core, 'consultant', tofc, 'demo'), (cons, 'consultant', tofc, 'demo'),
    (cons2, 'consultant', tofc, 'demo'), (chair, 'chair', tofc, 'demo'), (chair, 'training_core', tofc, 'demo'),
    (r1, 'resident', tofc, 'demo'), (r2, 'resident', tofc, 'demo'), (r3, 'resident', tofc, 'demo'), (r4, 'resident', tofc, 'demo')
  ) as x (person_id, role, granted_by, reason);
  insert into app.role_assignments (person_id, role, section, granted_by, reason, starts_on) values
    (cons, 'section_head', 'Cardiology', tofc, 'demo', s);

  insert into app.residents (person_id, resident_code, training_started_on) values
    (r1, 'R-0001', '2026-12-01'), (r2, 'R-0002', '2025-12-01'), (r3, 'R-0003', '2024-12-01'), (r4, 'R-0004', '2025-12-01');
  insert into app.resident_year_levels (resident_id, academic_year_id, year_level, section, recorded_by) values
    (r1, ay, 1, 'YL I', tofc), (r2, ay, 2, 'YL II', tofc), (r3, ay, 3, 'YL III', tofc), (r4, ay, 2, 'YL II', tofc);

  insert into app.rotation_assignments (resident_id, area_code, academic_year_id, starts_on, ends_on, supervisor_id, created_by) values
    (r1, 'WARDS', ay, s, '2026-12-31', cons, tofc),
    (r2, 'CARDIO', ay, s, '2026-12-31', null, tofc),
    (r3, 'ICU', ay, s, '2026-12-31', core, tofc),
    (r4, 'ER', ay, s, '2026-12-31', null, tofc),
    (r1, 'OPD', ay, '2027-01-01', '2027-01-31', cons, tofc),
    (r2, 'PULMO', ay, '2027-01-01', '2027-01-31', null, tofc);

  insert into app.supervision (supervisor_id, resident_id, area_code, relation, starts_on, ends_on, created_by) values
    (cons, null, 'CARDIO', 'evaluator', s, '2027-11-30', tofc),
    (core, r1, null, 'mentor', s, '2027-11-30', tofc),
    (core, r2, null, 'mentor', s, '2027-11-30', tofc),
    (tofc, r3, null, 'evaluator', s, '2027-11-30', admin),
    (chair, r4, null, 'evaluator', s, '2027-11-30', tofc);

  update app.rulesets set status = 'active' where id = '00000000-0000-4000-8000-000000000001';
  insert into app.requirements (resident_id, rule_id, academic_year_id, month_no, slot, period_start, period_end, due_on)
  select y.resident_id, rr.id, ay, m, sl, (s + make_interval(months => m - 1))::date,
         (s + make_interval(months => m) - interval '1 day')::date, (s + make_interval(months => m) - interval '1 day')::date
  from app.resident_year_levels y join app.requirement_rules rr on y.year_level = any (rr.year_levels)
  cross join lateral unnest(rr.months) m cross join lateral generate_series(1, rr.per_month) sl
  where y.academic_year_id = ay;
end $$;
