// Renders any template definition as a phone-friendly form, collects responses, and mirrors the server's section
// scoring for instant feedback (the server's computation is the one that is stored).
import { esc } from './dom.js';

export type Responses = {
  evaluation_type?: string; scores?: Record<string, number | 'NA'>; choices?: Record<string, string>;
  text?: Record<string, string>; agree?: Record<string, string>; next_step?: string; skill?: string; assistance?: string;
};

interface Opts { editable: boolean; skill?: string | null; lockSkill?: boolean }

const ID_WARNING = 'Do not write patient names, chart or hospital numbers, addresses or other identifying details.';

function band(def: any, scaleKey: string, v: number): string {
  const s = def.scales?.[scaleKey];
  const a = (s?.anchors ?? []).filter((x: any) => v >= x.from && v <= x.to).map((x: any) => x.label);
  return a.join(' / ');
}

function scoreControl(def: any, key: string, scaleKey: string, value: any, editable: boolean, naAllowed = false, label = '') {
  const s = def.scales?.[scaleKey];
  if (!s) return '';
  if (s.choices) {
    if (!editable) return `<div class="ro-value">${esc(value ?? 'Not marked')}</div>`;
    return `<div class="choice-row" role="radiogroup" aria-label="${esc(label)}">${s.choices.map((c: string) =>
      `<label class="pill pill-wide"><input type="radio" name="c:${esc(key)}" value="${esc(c)}" ${value === c ? 'checked' : ''}><span>${esc(c)}</span></label>`).join('')}</div>`;
  }
  if (!editable) {
    const txt = value === undefined ? 'Not scored' : value === 'NA' ? 'N/A' : `${value}${band(def, scaleKey, Number(value)) ? ' · ' + band(def, scaleKey, Number(value)) : ''}`;
    return `<div class="ro-value ${value === undefined ? 'muted' : ''}">${esc(txt)}</div>`;
  }
  const opts: string[] = [];
  for (let v = s.min; v <= s.max; v++) {
    const b = band(def, scaleKey, v);
    const tone = /UNSATIS|Disagree|Never/i.test(b || s.labels?.[v] || '') ? 'lo' : /EXCEL|Strongly Agree|Always/i.test(b || s.labels?.[v] || '') ? 'hi' : 'mid';
    opts.push(`<label class="pill tone-${tone}" title="${esc(b || s.labels?.[String(v)] || '')}"><input type="radio" name="s:${esc(key)}" value="${v}" ${Number(value) === v ? 'checked' : ''}><span>${v}</span></label>`);
  }
  if (naAllowed) opts.push(`<label class="pill"><input type="radio" name="s:${esc(key)}" value="NA" ${value === 'NA' ? 'checked' : ''}><span>N/A</span></label>`);
  const legend = s.anchors ? `<div class="anchors">${s.anchors.map((a: any) => `<span>${a.from}–${a.to} ${esc(a.label)}</span>`).join('')}</div>`
    : s.labels ? `<div class="anchors">${Object.entries(s.labels).sort((a, b) => Number(b[0]) - Number(a[0])).map(([k, l]) => `<span>${k} ${esc(l)}</span>`).join('')}</div>` : '';
  return `<div class="score-row ${s.max > 5 ? 'score-10' : 'score-5'}" role="radiogroup" aria-label="${esc(label)}">${opts.join('')}</div>${legend}
    <button type="button" class="link small" data-act="clear-score" data-key="${esc(key)}">Clear</button>`;
}

function textField(key: string, label: string, value: string | undefined, editable: boolean, required = false, rows = 3) {
  if (!editable) return value ? `<div class="field"><div class="label">${esc(label)}</div><div class="ro-text">${esc(value)}</div></div>` : '';
  return `<label class="field"><span class="label">${esc(label)}${required ? ' <span class="req">required</span>' : ''}</span>
    <textarea name="t:${esc(key)}" rows="${rows}" maxlength="4000">${esc(value ?? '')}</textarea></label>`;
}

export function localCompute(def: any, r: Responses) {
  const out: Record<string, { complete: boolean; score: number | null; scored: number; required: number }> = {};
  for (const sec of def.sections ?? []) {
    if (sec.scoring?.method !== 'sum_divided') continue;
    const items = (sec.items ?? []).filter((i: any) => i.scale && !i.optional);
    const vals = items.map((i: any) => r.scores?.[`${sec.key}.${i.key}`]).filter((v: any) => typeof v === 'number') as number[];
    const complete = vals.length === items.length && items.length > 0;
    out[sec.key] = { complete, scored: vals.length, required: items.length,
      score: complete ? Math.round((vals.reduce((a, b) => a + b, 0) / sec.scoring.divisor) * 100) / 100 : null };
  }
  return out;
}

export function renderForm(def: any, r: Responses, o: Opts): string {
  const parts: string[] = [];
  const typeField = (def.header_fields ?? []).find((f: any) => f.key === 'evaluation_type');
  if (typeField) {
    const cur = r.evaluation_type;
    parts.push(`<fieldset class="card"><legend>Evaluation</legend>${o.editable ? `<div class="choice-row">${['formative', 'summative'].map((v) =>
      `<label class="pill pill-wide"><input type="radio" name="evaluation_type" value="${v}" ${cur === v ? 'checked' : ''}><span>${v === 'formative' ? 'Formative Evaluation' : 'Summative Evaluation'}</span></label>`).join('')}</div>`
      : `<div class="ro-value">${esc(cur === 'summative' ? 'Summative Evaluation' : cur === 'formative' ? 'Formative Evaluation' : '—')}</div>`}</fieldset>`);
  }
  const headText = (def.header_fields ?? []).filter((f: any) => f.type === 'text');
  if (headText.length) parts.push(`<section class="card">${headText.map((f: any) => textField(f.key, f.label, r.text?.[f.key], o.editable, !!f.required, 1)).join('')}</section>`);
  if (def.instructions?.length && o.editable) {
    parts.push(`<details class="card"><summary>Instructions printed on the form</summary>${def.instructions.map((i: string) => `<p>${esc(i)}</p>`).join('')}</details>`);
  }

  // DOPS: one procedure per attempt
  if (def.skills) {
    const skill = r.skill ?? o.skill ?? '';
    const sk = def.skills.find((s: any) => s.key === skill);
    parts.push(`<fieldset class="card"><legend>Procedure</legend>${o.editable && !o.lockSkill ? `<select name="skill" data-act="skill-change">
      <option value="">Choose…</option>${def.skills.map((s: any) => `<option value="${esc(s.key)}" ${s.key === skill ? 'selected' : ''}>${esc(s.skill_name)} (${s.category})</option>`).join('')}</select>`
      : `<div class="ro-value">${esc(sk ? `${sk.skill_name} — ${sk.category}` : 'Not chosen')}</div>`}
      <div class="label">Level of assistance</div>${o.editable ? `<div class="choice-row">${def.assistance_levels.map((a: any) =>
        `<label class="pill pill-wide"><input type="radio" name="assistance" value="${esc(a.key)}" ${r.assistance === a.key ? 'checked' : ''}><span>${esc(a.label)}</span></label>`).join('')}</div>`
        : `<div class="ro-value">${esc(def.assistance_levels.find((a: any) => a.key === r.assistance)?.label ?? '—')}</div>`}</fieldset>`);
    if (sk) {
      parts.push(`<section class="card"><h3>${esc(sk.title)}</h3><p class="hint">Score every step. A missed step means the assessment must be repeated.</p>
        <ol class="items">${sk.items.map((it: any) => {
          const k = `${sk.key}.${it.key}`;
          return `<li class="item"><div class="item-text">${esc(it.text).replace(/\n/g, '<br>')}</div>${scoreControl(def, k, it.scale, r.scores?.[k], o.editable, false, it.text)}
            ${textField(`${k}.feedback`, sk.item_feedback_label ?? 'Feedback', r.text?.[`${k}.feedback`], o.editable, false, 1)}</li>`; }).join('')}</ol></section>`);
    }
  }

  // Form 3: questions with answer lines, agree/disagree, comments, then a score
  for (const sec of def.sections ?? []) {
    if (sec.questions) {
      parts.push(`<section class="card"><h3>${esc(sec.title)}</h3>${sec.questions.map((q: any) => {
        const lines = Math.max(q.answer_lines, 1);
        const rows = Array.from({ length: lines }, (_, i) => {
          const lk = `${q.key}.line${i + 1}`;
          return `<div class="answer-line">${o.editable ? `<input name="t:${esc(lk)}" value="${esc(r.text?.[lk] ?? '')}" maxlength="400" aria-label="${esc(q.text)} ${q.answer_lines ? i + 1 : ''}" placeholder="${q.answer_lines ? i + 1 + '.' : 'Answer'}">` : `<span>${esc(r.text?.[lk] ?? '')}</span>`}
            ${o.editable ? `<span class="mini-choice">${['Agree', 'Disagree'].map((v) => `<label class="pill pill-sm"><input type="radio" name="a:${esc(lk)}" value="${v}" ${r.agree?.[lk] === v ? 'checked' : ''}><span>${v}</span></label>`).join('')}</span>` : `<em>${esc(r.agree?.[lk] ?? '')}</em>`}</div>`;
        }).join('');
        const scoreHtml = def.score_points?.includes(q.key) ? `<div class="label">Score</div>${scoreControl(def, q.key, 's10', r.scores?.[q.key], o.editable, false, q.text)}` : '';
        return `<div class="question"><div class="item-text">${esc(q.text)}</div>${rows}${textField(`${q.key}.comment`, 'Comments / Feedback', r.text?.[`${q.key}.comment`], o.editable, false, 1)}${scoreHtml}</div>`;
      }).join('')}</section>`);
      continue;
    }
    if (!sec.items) continue;
    const comp = localCompute(def, r)[sec.key];
    let lastGroup = '';
    const items = sec.items.map((it: any) => {
      const k = `${sec.key}.${it.key}`;
      const grp = it.group && it.group !== lastGroup ? `<li class="group-head">${esc(it.group)}</li>` : '';
      lastGroup = it.group ?? lastGroup;
      const parent = it.parent ? `<span class="muted">${esc(it.parent)} </span>` : '';
      const scale = def.scales?.[it.scale];
      const val = scale?.choices ? r.choices?.[k] : r.scores?.[k];
      const itemFields = (sec.item_fields ?? []).map((f: any) => textField(`${k}.${f.key}`, f.label, r.text?.[`${k}.${f.key}`], o.editable, false, 1)).join('');
      return `${grp}<li class="item"><div class="item-text">${/^\d|^[a-z]$|^[IVX]+$/.test(it.key) ? `<b>${esc(it.key)}.</b> ` : ''}${parent}${esc(it.text)}${it.optional ? ' <span class="muted">(if any)</span>' : ''}</div>
        ${scoreControl(def, k, it.scale, val, o.editable, it.na_allowed, it.text)}${itemFields}</li>`;
    }).join('');
    const scoreLine = sec.scoring?.method === 'sum_divided'
      ? `<div class="section-score" data-sec="${esc(sec.key)}">${esc(sec.scoring.label)} <b>${comp?.complete ? comp.score!.toFixed(2) : `Incomplete (${comp?.scored ?? 0}/${comp?.required ?? 0} scored)`}</b></div>` : '';
    const applies = sec.applies_to ? `<p class="hint">Section shown only for: ${esc(sec.applies_to.join(', ').replace(/_/g, ' '))}.</p>` : '';
    parts.push(`<section class="card" data-section="${esc(sec.key)}"><h3>${esc(sec.title || 'Assessment')}</h3>${applies}<ol class="items">${items}</ol>${scoreLine}
      ${(sec.fields ?? []).map((f: any) => textField(`${sec.key}.${f.key}`, f.label, r.text?.[`${sec.key}.${f.key}`], o.editable)).join('')}</section>`);
  }

  const fields = [...(def.fields ?? []), ...(def.narrative ?? []).filter((n: any) => !n.owner || n.owner !== 'resident')];
  if (fields.length) {
    parts.push(`<section class="card"><h3>Feedback</h3>${fields.map((f: any) => textField(f.key, f.label, r.text?.[f.key], o.editable, !!f.required, 4)).join('')}</section>`);
  }
  parts.push(`<section class="card app-field"><h3>Agreed next step</h3><p class="hint">App field — not printed on the PCP form. Shown to the resident with the feedback.</p>
    ${o.editable ? `<textarea name="next_step" rows="2" maxlength="2000">${esc(r.next_step ?? '')}</textarea>` : `<div class="ro-text">${esc(r.next_step || '—')}</div>`}</section>`);
  if (o.editable) parts.push(`<p class="hint privacy">${esc(ID_WARNING)}</p>`);
  return parts.join('');
}

export function collect(root: HTMLElement, base: Responses): Responses {
  const r: Responses = { scores: {}, choices: {}, text: {}, agree: {} };
  const et = root.querySelector<HTMLInputElement>('input[name="evaluation_type"]:checked');
  if (et) r.evaluation_type = et.value;
  const skill = root.querySelector<HTMLSelectElement>('select[name="skill"]');
  r.skill = skill ? skill.value || undefined : base.skill;
  const asst = root.querySelector<HTMLInputElement>('input[name="assistance"]:checked');
  if (asst) r.assistance = asst.value;
  root.querySelectorAll<HTMLInputElement>('input[type=radio]:checked').forEach((i) => {
    const [kind, ...rest] = i.name.split(':');
    const key = rest.join(':');
    if (kind === 's') r.scores![key] = i.value === 'NA' ? 'NA' : Number(i.value);
    if (kind === 'c') r.choices![key] = i.value;
    if (kind === 'a') r.agree![key] = i.value;
  });
  root.querySelectorAll<HTMLTextAreaElement | HTMLInputElement>('[name^="t:"]').forEach((t) => {
    if (t.value.trim()) r.text![t.name.slice(2)] = t.value;
  });
  const ns = root.querySelector<HTMLTextAreaElement>('textarea[name="next_step"]');
  if (ns && ns.value.trim()) r.next_step = ns.value;
  for (const k of ['scores', 'choices', 'text', 'agree'] as const) if (!Object.keys(r[k]!).length) delete r[k];
  if (!r.skill) delete r.skill;
  return r;
}

export function summary(def: any, r: Responses, computed?: any): string {
  const comp = computed?.sections ?? localCompute(def, r);
  const rows = (def.sections ?? []).filter((s: any) => s.scoring?.method === 'sum_divided').map((s: any) => {
    const c = comp[s.key];
    return `<li><span>${esc(s.title || 'Total')}</span><b>${c?.complete ? Number(c.score).toFixed(2) : 'Incomplete'}</b></li>`;
  }).join('');
  const dops = computed?.skill ? `<li><span>Steps scored</span><b>${computed.scored_steps}/${computed.steps}</b></li>
    <li><span>Lowest step</span><b>${computed.lowest_step ?? '—'}</b></li>${computed.step_missed ? '<li class="bad">A step was missed — this attempt must be repeated.</li>' : ''}` : '';
  return rows || dops ? `<ul class="summary">${rows}${dops}</ul>` : '<p class="hint">This form has no printed score.</p>';
}
