-- Test helpers (local test database only).
create schema if not exists t;
grant usage on schema t to authenticated;

-- Act as a demo user: sets the JWT claim that auth.uid() reads. Follow with `set role authenticated`.
create or replace function t.claims(p_email text) returns text language sql security definer as $$
  select set_config('request.jwt.claims', json_build_object('sub', (select id from auth.users where email = p_email),
                    'role', 'authenticated')::text, false)
$$;

create or replace function t.pid(p_email text) returns uuid language sql stable security definer set search_path = '' as $$
  select id from app.people where email = p_email
$$;

create or replace function t.ok(p_cond boolean, p_label text) returns text language plpgsql as $$
begin
  if p_cond is distinct from true then raise exception 'NOT OK: %', p_label; end if;
  return 'ok ' || p_label;
end $$;

-- Run SQL that must fail with the given SQLSTATE.
create or replace function t.fails(p_sql text, p_state text, p_label text) returns text language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    if sqlstate = p_state then return 'ok ' || p_label || ' (' || sqlstate || ')'; end if;
    raise exception 'NOT OK: % — expected %, got % %', p_label, p_state, sqlstate, sqlerrm;
  end;
  raise exception 'NOT OK: % — expected error %, but it succeeded', p_label, p_state;
end $$;

-- Requirement id for a resident/rule/month (bypasses RLS: tests only).
create or replace function t.req(p_email text, p_rule text, p_month int) returns uuid
language sql stable security definer set search_path = '' as $$
  select q.id from app.requirements q join app.requirement_rules rr on rr.id = q.rule_id
  where q.resident_id = t.pid(p_email) and rr.code = p_rule and q.month_no = p_month and q.slot = 1
$$;

create or replace function t.rv(p_id uuid) returns int language sql stable security definer set search_path = '' as $$
  select row_version from app.assessments where id = p_id
$$;

grant execute on all functions in schema t to authenticated;
