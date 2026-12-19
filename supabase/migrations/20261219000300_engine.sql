-- Scoring and validation engine. Pure functions over a template definition and a responses document:
--   responses = { "evaluation_type": "formative"|"summative",
--                 "scores":  { "<section>.<item>": 1..10 | "NA" },
--                 "choices": { "<section>.<item>": "<one of the printed columns>" },
--                 "text":    { "<field key>": "..." },
--                 "next_step": "...", "skill": "M1", "assistance": "without_assist" }
-- Nothing here invents a composite score: only sections whose template declares scoring are scored.

-- Every scorable item of a definition (for DOPS only the chosen skill's steps).
create or replace function app.score_items(p_def jsonb, p_skill text default null)
returns table (key text, section text, kind text, min_v int, max_v int, na_allowed boolean, optional boolean, choices jsonb)
language sql immutable set search_path = '' as $$
  with secs as (
    select s.value as sec from jsonb_array_elements(coalesce(p_def->'sections', '[]'::jsonb)) s
    union all
    select k.value from jsonb_array_elements(coalesce(p_def->'skills', '[]'::jsonb)) k
    where k.value->>'key' = p_skill
  ), items as (
    select sec->>'key' as section, i.value as item
    from secs, jsonb_array_elements(coalesce(sec->'items', '[]'::jsonb)) i
  )
  select section || '.' || (item->>'key'),
         section,
         case when p_def->'scales'->(item->>'scale') ? 'choices' then 'choice' else 'score' end,
         (p_def->'scales'->(item->>'scale')->>'min')::int,
         (p_def->'scales'->(item->>'scale')->>'max')::int,
         coalesce((item->>'na_allowed')::boolean, false),
         coalesce((item->>'optional')::boolean, false),
         p_def->'scales'->(item->>'scale')->'choices'
  from items
  where item ? 'scale'
  union all
  -- Form 3: one 1-10 score after each listed block
  select sp.value, split_part(sp.value, '.', 1), 'score', 1, 10, false, false, null::jsonb
  from jsonb_array_elements_text(coalesce(p_def->'score_points', '[]'::jsonb)) sp(value)
$$;

create or replace function app.validate_responses(p_def jsonb, p_resp jsonb, p_skill text default null)
returns void language plpgsql immutable set search_path = '' as $$
declare
  k text; v jsonb; it record; allowed_text text[]; prefixes text[];
begin
  if p_resp is null or jsonb_typeof(p_resp) <> 'object' then
    raise exception 'responses must be an object' using errcode = '22023';
  end if;
  for k in select jsonb_object_keys(p_resp) loop
    if k not in ('evaluation_type', 'scores', 'choices', 'text', 'next_step', 'skill', 'assistance', 'agree') then
      raise exception 'unknown response field: %', k using errcode = '22023';
    end if;
  end loop;
  if p_resp ? 'evaluation_type' and p_resp->>'evaluation_type' not in ('formative', 'summative') then
    raise exception 'evaluation_type must be formative or summative' using errcode = '22023';
  end if;
  if p_resp ? 'assistance' and p_resp->>'assistance' not in ('without_assist', 'with_assist') then
    raise exception 'assistance must be without_assist or with_assist' using errcode = '22023';
  end if;
  if length(coalesce(p_resp->>'next_step', '')) > 2000 then
    raise exception 'next step is too long' using errcode = '22023';
  end if;

  for k, v in select * from jsonb_each(coalesce(p_resp->'scores', '{}'::jsonb)) loop
    select * into it from app.score_items(p_def, p_skill) s where s.key = k and s.kind = 'score';
    if not found then raise exception 'unknown scored item: %', k using errcode = '22023'; end if;
    if jsonb_typeof(v) = 'string' and v #>> '{}' = 'NA' then
      if not it.na_allowed then raise exception 'N/A is not allowed for %', k using errcode = '22023'; end if;
    elsif jsonb_typeof(v) <> 'number' or (v #>> '{}')::numeric <> trunc((v #>> '{}')::numeric)
          or (v #>> '{}')::int < it.min_v or (v #>> '{}')::int > it.max_v then
      raise exception 'score for % must be a whole number from % to %', k, it.min_v, it.max_v using errcode = '22023';
    end if;
  end loop;

  for k, v in select * from jsonb_each(coalesce(p_resp->'choices', '{}'::jsonb)) loop
    select * into it from app.score_items(p_def, p_skill) s where s.key = k and s.kind = 'choice';
    if not found then raise exception 'unknown choice item: %', k using errcode = '22023'; end if;
    if not (it.choices ? (v #>> '{}')) then
      raise exception 'invalid choice for %', k using errcode = '22023';
    end if;
  end loop;

  for k, v in select * from jsonb_each(coalesce(p_resp->'agree', '{}'::jsonb)) loop
    if v #>> '{}' not in ('Agree', 'Disagree') then
      raise exception 'agree/disagree value for % is invalid', k using errcode = '22023';
    end if;
  end loop;

  -- free text: top-level fields, narrative, or keys under a known section / skill / question
  select array_agg(f->>'key') into allowed_text from (
    select jsonb_array_elements(coalesce(p_def->'fields', '[]'::jsonb)) f
    union all select jsonb_array_elements(coalesce(p_def->'narrative', '[]'::jsonb))
    union all select h from jsonb_array_elements(coalesce(p_def->'header_fields', '[]'::jsonb)) h where h->>'type' = 'text') x;
  select array_agg(distinct pre) into prefixes from (
    select (s->>'key') || '.' as pre from jsonb_array_elements(coalesce(p_def->'sections', '[]'::jsonb)) s
    union all select (q->>'key') || '.' from jsonb_array_elements(coalesce(p_def->'sections', '[]'::jsonb)) s,
                                            jsonb_array_elements(coalesce(s->'questions', '[]'::jsonb)) q
    union all select (k2->>'key') || '.' from jsonb_array_elements(coalesce(p_def->'skills', '[]'::jsonb)) k2
                                       where k2->>'key' = p_skill) y;
  for k, v in select * from jsonb_each(coalesce(p_resp->'text', '{}'::jsonb)) loop
    if jsonb_typeof(v) <> 'string' then raise exception 'text for % must be a string', k using errcode = '22023'; end if;
    if length(v #>> '{}') > 4000 then raise exception 'text for % is too long', k using errcode = '22023'; end if;
    if not (k = any (coalesce(allowed_text, '{}'))
            or exists (select 1 from unnest(coalesce(prefixes, '{}')) p where left(k, length(p)) = p)) then
      raise exception 'unknown text field: %', k using errcode = '22023';
    end if;
  end loop;
end $$;

-- Section scores, completeness and the performance outcome. MPL 7 comes from Form 2 (A).
create or replace function app.compute(p_def jsonb, p_resp jsonb, p_skill text default null)
returns jsonb language plpgsql immutable set search_path = '' as $$
declare
  sec jsonb; out_sections jsonb := '{}'::jsonb; total numeric; n int; needed int; missing text[];
  any_complete boolean := false; any_below boolean := false; all_complete boolean := true; scored_template boolean := false;
  divisor numeric; skill_def jsonb; steps int; scored_steps int; min_step int; mean_step numeric; s_missing text[];
  mpl int := 7;
begin
  for sec in select value from jsonb_array_elements(coalesce(p_def->'sections', '[]'::jsonb)) loop
    if sec->'scoring'->>'method' = 'sum_divided' then
      scored_template := true;
      divisor := (sec->'scoring'->>'divisor')::numeric;
      select count(*) filter (where not i.optional),
             count(*) filter (where p_resp->'scores' ? i.key and jsonb_typeof(p_resp->'scores'->i.key) = 'number'),
             sum((p_resp->'scores'->>i.key)::numeric) filter (where jsonb_typeof(p_resp->'scores'->i.key) = 'number'),
             array_agg(i.key) filter (where not i.optional and not (p_resp->'scores' ? i.key and jsonb_typeof(p_resp->'scores'->i.key) = 'number'))
        into needed, n, total, missing
        from app.score_items(p_def, p_skill) i where i.section = sec->>'key' and i.kind = 'score';
      if coalesce(array_length(missing, 1), 0) = 0 and n > 0 then
        any_complete := true;
        out_sections := out_sections || jsonb_build_object(sec->>'key', jsonb_build_object(
          'complete', true, 'sum', total, 'divisor', divisor, 'score', round(total / divisor, 2)));
        if total / divisor < mpl then any_below := true; end if;
      else
        all_complete := false;
        out_sections := out_sections || jsonb_build_object(sec->>'key', jsonb_build_object(
          'complete', false, 'scored', n, 'required', needed, 'missing', to_jsonb(coalesce(missing, '{}')), 'score', null));
      end if;
    end if;
  end loop;

  if p_def ? 'skills' then
    select k.value into skill_def from jsonb_array_elements(p_def->'skills') k where k.value->>'key' = p_skill;
    if skill_def is null then
      return jsonb_build_object('outcome', 'incomplete', 'error', 'no procedure selected');
    end if;
    select count(*), count(*) filter (where jsonb_typeof(p_resp->'scores'->i.key) = 'number'),
           min((p_resp->'scores'->>i.key)::int) filter (where jsonb_typeof(p_resp->'scores'->i.key) = 'number'),
           round(avg((p_resp->'scores'->>i.key)::numeric) filter (where jsonb_typeof(p_resp->'scores'->i.key) = 'number'), 2),
           array_agg(i.key) filter (where jsonb_typeof(p_resp->'scores'->i.key) is distinct from 'number')
      into steps, scored_steps, min_step, mean_step, s_missing
      from app.score_items(p_def, p_skill) i;
    return jsonb_build_object(
      'skill', p_skill, 'category', skill_def->>'category', 'steps', steps, 'scored_steps', scored_steps,
      'missed_steps', to_jsonb(coalesce(s_missing, '{}')), 'lowest_step', min_step, 'mean_step', mean_step,
      'step_missed', coalesce(array_length(s_missing, 1), 0) > 0,
      'outcome', case when coalesce(array_length(s_missing, 1), 0) > 0 then 'incomplete'
                      when min_step < mpl then 'below_mpl' else 'meets_mpl' end);
  end if;

  return jsonb_build_object(
    'sections', out_sections,
    'outcome', case when not scored_template then 'not_scored'
                    when not any_complete then 'incomplete'
                    when any_below then 'below_mpl'
                    when all_complete then 'meets_mpl'
                    else 'incomplete' end,
    'all_sections_complete', scored_template and all_complete);
end $$;

-- MSF summary over a set of answer documents: N/A and unanswered are excluded and counted separately.
create or replace function app.msf_item_stats(p_def jsonb, p_answers jsonb[])
returns jsonb language sql immutable set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'key', i.key, 'section', i.section,
           'n_scored', (select count(*) from unnest(p_answers) a where jsonb_typeof(a->i.key) = 'number'),
           'n_na', (select count(*) from unnest(p_answers) a where a->>i.key = 'NA'),
           'n_missing', (select count(*) from unnest(p_answers) a where not (a ? i.key)),
           'mean', (select round(avg((a->>i.key)::numeric), 2) from unnest(p_answers) a where jsonb_typeof(a->i.key) = 'number'))
         order by i.key), '[]'::jsonb)
  from app.score_items(p_def) i where i.kind = 'score'
$$;
