// Reflection and self-assessment (resident-authored), reviewer screen, learning contracts, DOPS record, MSF surveys
// (respondent), MSF reports (independent reviewer / released summary) and MSF set-up for officers.
import { rpc, newToken } from './api.js';
import { esc, fmtDate, fmtDateTime, fmtTime, toast, sheet, empty, badge } from './dom.js';
import { renderForm, collect, type Responses } from './form.js';
import type { Ctx } from './app.js';

const backToLog = (ctx: Ctx) => (location.hash === '#/r/log' ? logHub(ctx) : ctx.go('#/r/log'));
const ID_WARNING = 'Do not write patient names, chart or hospital numbers, addresses or other identifying details.';

// ---------------------------------------------------------------- resident: Log Activity hub
export async function logHub(ctx: Ctx) {
  const [subs, home, contracts, surveys] = await Promise.all([rpc<any[]>('list_submissions', { role: 'mine' }), rpc('resident_home'),
    rpc<any[]>('my_contracts', { resident_id: ctx.me.person.id }), rpc<any[]>('my_surveys')]);
  const reqId = ctx.params.get('req');
  const req = reqId ? home.items.find((i: any) => i.id === reqId) : null;
  if (req && (req.template_code === 'F11-REFLECT' || req.template_code === 'F09-SELF')) return writeSubmission(ctx, null, req.template_code, req);
  const open = ctx.params.get('open');
  if (open) return writeSubmission(ctx, subs.find((s) => s.id === open) ?? null, null, null);
  ctx.main.innerHTML = `<h2 class="section-title">Log Activity</h2>
    <div class="actions"><button class="btn btn-primary" data-new="F11-REFLECT">New reflection paper</button><button class="btn" data-new="F09-SELF">New self-assessment</button>
      ${home.rotation?.contract_template ? `<button class="btn" data-contract="${esc(home.rotation.id)}">Learning contract — ${esc(home.rotation.area)}</button>` : ''}
      <a class="btn" href="#/dops">DOPS record</a></div>
    ${surveys.length ? `<section class="card warn-card"><h3>Feedback surveys to answer</h3><a class="btn btn-primary" href="#/survey">Answer ${surveys.length} survey(s)</a></section>` : ''}
    <h3 class="section-title">Reflections and self-assessments</h3>
    ${subs.length ? `<ul class="rows">${subs.map((s) => `<li class="row"><div class="row-main"><div class="row-title">${esc(s.title)}</div>
      <div class="row-meta">${badge(s.status === 'reviewed' ? 'Reviewed' : s.status === 'submitted' ? 'With reviewer' : s.status === 'returned' ? 'Returned to you' : 'Draft',
        s.status === 'reviewed' ? 'ok' : s.status === 'returned' || s.status === 'draft' ? 'warn' : 'neutral')} ${s.reviewer ? '· ' + esc(s.reviewer) : ''} · updated ${fmtDateTime(s.updated_at)}</div></div>
      <div class="row-action"><a class="btn ${s.status === 'draft' || s.status === 'returned' ? 'btn-primary' : 'btn-ghost'}" href="#/r/log?open=${esc(s.id)}">${s.status === 'reviewed' && !s.acknowledged_at ? 'Read feedback' : 'Open'}</a></div></li>`).join('')}</ul>` : empty('Nothing written yet.')}
    <h3 class="section-title">Learning contracts</h3>
    ${contracts.length ? `<ul class="rows">${contracts.map((c) => `<li class="row"><div class="row-main"><div class="row-title">${esc(c.area)}</div><div class="row-meta">${fmtDate(c.starts_on)} – ${fmtDate(c.ends_on)} · ${esc(c.status.replace('_', ' '))}</div></div>
      <div class="row-action"><a class="btn btn-ghost" href="#/contract/${esc(c.id)}">Open</a></div></li>`).join('')}</ul>` : empty('No learning contract opened yet.')}`;
  ctx.main.querySelectorAll<HTMLElement>('[data-new]').forEach((b) => b.addEventListener('click', () => writeSubmission(ctx, null, b.dataset.new!, null)));
  ctx.main.querySelector<HTMLElement>('[data-contract]')?.addEventListener('click', async (e) => {
    try { const out = await rpc('open_contract', { rotation_id: (e.currentTarget as HTMLElement).dataset.contract }); ctx.go(`#/contract/${out.id}`); }
    catch (x) { toast((x as Error).message, 'error'); }
  });
}

async function writeSubmission(ctx: Ctx, sub: any | null, code: string | null, req: any | null) {
  const tcode = sub?.template_code ?? code!;
  const tpl = await rpc('get_template', { code: tcode });
  const def = tpl.definition;
  let id: string | null = sub?.id ?? null;
  let rv: number = sub?.row_version ?? 0;
  const token = newToken();
  let content: any = sub?.content ?? {};
  const editable = !sub || sub.status === 'draft' || sub.status === 'returned';
  const reviewers = editable ? await rpc<any[]>('eligible_evaluators', {}) : [];
  const review = sub?.review;
  const bodyFor = () => tcode === 'F11-REFLECT' ? `
      <details class="card"><summary>What makes a good reflection (PCP OBE manual p. 49)</summary><ol>${def.resident_guide.map((g: string) => `<li>${esc(g)}</li>`).join('')}</ol>
        ${def.instructions.slice(0, 2).map((i: string) => `<p class="hint">${esc(i)}</p>`).join('')}</details>
      <section class="card"><label class="field"><span class="label">Title</span><input name="title" maxlength="120" value="${esc(content.title ?? '')}" ${editable ? '' : 'disabled'}></label>
      <label class="field"><span class="label">Reflection paper</span><textarea name="paper" rows="14" maxlength="20000" ${editable ? '' : 'disabled'}>${esc(content.paper ?? '')}</textarea></label>
      <p class="hint privacy">${esc(ID_WARNING)}</p></section>`
    : `<form id="selfform">${renderForm({ ...def, narrative: [], fields: [] }, content, { editable })}</form>
      <section class="card">${def.narrative.filter((n: any) => n.owner === 'resident').map((n: any) => editable
        ? `<label class="field"><span class="label">${esc(n.label)}</span><textarea name="t:${esc(n.key)}" rows="3" maxlength="4000">${esc(content.text?.[n.key] ?? '')}</textarea></label>`
        : `<div class="field"><div class="label">${esc(n.label)}</div><div class="ro-text">${esc(content.text?.[n.key] ?? '')}</div></div>`).join('')}</section>`;
  ctx.main.innerHTML = `<a class="back" href="#/r/log">← Log Activity</a>
    <section class="card"><h2>${esc(def.title)}</h2><p class="muted">${esc(def.printed_label ?? '')}${req ? ` · for ${esc(req.title)} M${req.month_no}` : ' · event-driven'}</p>
      ${sub?.status === 'returned' && review?.returned_reason ? `<p class="reason">Returned: “${esc(review.returned_reason)}”</p>` : ''}</section>
    <div id="sub-body">${bodyFor()}</div>
    ${sub?.status === 'reviewed' ? `<section class="card"><h3>Reviewer’s feedback — ${esc(sub.reviewer)}</h3>
      ${tcode === 'F11-REFLECT' ? renderForm({ ...def, narrative: [] }, review, { editable: false }) : `<div class="ro-text">${esc(review?.text?.tcf_feedback ?? '')}</div>`}
      ${sub.acknowledged_at ? badge('Acknowledged', 'ok') : '<button class="btn btn-primary" data-act="ack">Acknowledge receipt</button>'}
      <a class="btn" href="print.html#sub=${esc(sub.id)}" target="_blank" rel="noopener">PDF on the original form</a></section>` : ''}
    ${editable ? `<div class="savebar"><span class="save-state">${sub ? 'Saved' : 'Not saved yet'}</span><span class="savebar-actions">
      <button class="btn btn-primary" data-act="submit">Submit for review…</button></span></div>` : ''}`;
  if (!editable) {
    ctx.main.querySelector('[data-act="ack"]')?.addEventListener('click', async () => { await rpc('acknowledge_submission', { id }); toast('Acknowledged.'); await backToLog(ctx); });
    return;
  }
  const body = ctx.main.querySelector('#sub-body') as HTMLElement;
  const state = ctx.main.querySelector('.save-state') as HTMLElement;
  let timer: number | undefined, dirty = false;
  const gather = () => {
    if (tcode === 'F11-REFLECT') return { title: (body.querySelector('[name=title]') as HTMLInputElement).value, paper: (body.querySelector('[name=paper]') as HTMLTextAreaElement).value };
    const r: Responses = collect(body.querySelector('#selfform') as HTMLElement, {});
    const text: Record<string, string> = {};
    body.querySelectorAll<HTMLTextAreaElement>('section textarea[name^="t:"]').forEach((t) => { if (t.value.trim()) text[t.name.slice(2)] = t.value; });
    delete r.next_step;
    return { ...(r.scores ? { scores: r.scores } : {}), ...(Object.keys(text).length ? { text } : {}) };
  };
  // saves run one at a time, so a slow first save can never race a later one
  let chain: Promise<boolean> = Promise.resolve(true);
  const save = (): Promise<boolean> => (chain = chain.then(saveNow, saveNow));
  const saveNow = async (): Promise<boolean> => {
    content = gather(); state.textContent = 'Saving…'; state.classList.remove('bad');
    try {
      const out = await rpc('save_submission', id ? { id, row_version: rv, content, title: content.title } :
        { template_code: tcode, client_token: token, content, title: content.title ?? (tcode === 'F09-SELF' ? 'Self-assessment' : null), requirement_id: req?.id ?? null });
      id = out.id; rv = out.row_version; dirty = false; state.textContent = `Saved ${fmtTime(out.saved_at ?? new Date())}`; return true;
    } catch (x) { state.textContent = `Not saved: ${(x as Error).message}`; state.classList.add('bad'); return false; }
  };
  body.addEventListener('input', () => { dirty = true; state.textContent = 'Unsaved changes'; window.clearTimeout(timer); timer = window.setTimeout(save, 1500); });
  body.addEventListener('change', () => { dirty = true; window.clearTimeout(timer); timer = window.setTimeout(save, 800); });
  ctx.main.querySelector('[data-act="submit"]')!.addEventListener('click', async () => {
    if ((dirty || !id) && !(await save())) return;
    const eligible = tcode === 'F09-SELF' ? reviewers : reviewers;
    await sheet('Submit for review', `<form id="sub">${eligible.map((e, i) => `<label class="radio-card"><input type="radio" name="rv" value="${esc(e.id)}" ${i === 0 ? 'checked' : ''}><span><b>${esc(e.full_name)}</b><small>${esc(e.display_title ?? '')}</small></span></label>`).join('') || '<p>No reviewer is assigned to you.</p>'}
      ${tcode === 'F09-SELF' ? '<p class="hint">Form 9 is discussed with and signed by Training Core Faculty.</p>' : ''}
      <button class="btn btn-primary btn-block">Submit</button></form>`, (root, close) => {
      root.querySelector('#sub')!.addEventListener('submit', async (e) => {
        e.preventDefault();
        try { await rpc('submit_submission', { id, row_version: rv, reviewer_id: new FormData(e.target as HTMLFormElement).get('rv') }); close(); toast('Submitted.'); await backToLog(ctx); }
        catch (x) { toast((x as Error).message, 'error'); }
      });
    });
  });
}

// ---------------------------------------------------------------- reviewer: one submission
export async function reviewScreen(ctx: Ctx, id: string) {
  const list = await rpc<any[]>('list_submissions', {});
  const s = list.find((x) => x.id === id);
  if (!s) { ctx.main.innerHTML = empty('Submission not found or not assigned to you.'); return; }
  const def = (await rpc('get_template', { code: s.template_code })).definition;
  ctx.main.innerHTML = `<a class="back" href="#/e/queue?tab=reviews">← Queue</a>
    <section class="card"><h2>${esc(def.title)}</h2><p class="muted">${esc(s.resident)} · submitted ${fmtDateTime(s.submitted_at)}</p></section>
    <section class="card">${s.template_code === 'F11-REFLECT' ? `<h3>${esc(s.content.title ?? 'Reflection')}</h3><div class="ro-text">${esc(s.content.paper ?? '')}</div>`
      : renderForm({ ...def, narrative: def.narrative.filter((n: any) => n.owner === 'resident') }, s.content, { editable: false })}</section>
    ${s.status === 'submitted' && s.is_reviewer ? `<form id="rev">${s.template_code === 'F11-REFLECT' ? renderForm({ ...def, narrative: [] }, {}, { editable: true }).replace(/<section class="card app-field">[\s\S]*?<\/section>/, '')
      : `<section class="card"><label class="field"><span class="label">Feedback of discussion with training core faculty:</span><textarea name="t:tcf_feedback" rows="4"></textarea></label></section>`}
      <section class="card"><label class="check"><input type="checkbox" id="attest"> <span>I reviewed this and discussed it with the resident. Signed as <b>${esc(ctx.me.person.full_name)}</b>.</span></label>
      <div class="actions"><button class="btn btn-ghost" type="button" data-act="return">Return for revision…</button><button class="btn btn-primary">Sign review</button></div></section></form>` : ''}`;
  const form = ctx.main.querySelector('#rev') as HTMLFormElement | null;
  form?.addEventListener('submit', async (e) => {
    e.preventDefault();
    if (!(form.querySelector('#attest') as HTMLInputElement).checked) { toast('Tick the attestation to sign.', 'error'); return; }
    const r = collect(form, {}); delete r.next_step;
    try { await rpc('review_submission', { id, row_version: s.row_version, attest: true, review: r }); toast('Review signed.'); ctx.go('#/e/queue?tab=reviews'); }
    catch (x) { toast((x as Error).message, 'error'); }
  });
  ctx.main.querySelector('[data-act="return"]')?.addEventListener('click', async () => {
    const reason = prompt('What should the resident revise?'); if (!reason) return;
    try { await rpc('review_submission', { id, row_version: s.row_version, decision: 'return', reason }); toast('Returned.'); ctx.go('#/e/queue'); } catch (x) { toast((x as Error).message, 'error'); }
  });
}

// ---------------------------------------------------------------- learning contract
export async function contractScreen(ctx: Ctx, id: string) {
  const c = await rpc('get_contract', { id });
  const isResident = c.resident_id === ctx.me.person.id;
  let tableNo = 0;
  const blocks = (c.blocks as any[]).map((b) => {
    if (b.type === 'text') return `<p class="lc-text">${esc(b.text)}</p>`;
    if (b.type === 'table') return `<details class="card"><summary>Schedule / table (page ${b.page})</summary><table class="simple">${b.rows.map((r: string[]) => `<tr>${r.map((x) => `<td>${esc(x)}</td>`).join('')}</tr>`).join('')}</table></details>`;
    tableNo++;
    return `<section class="card lc-table"><div class="muted small">${esc(b.columns.slice(0, 2).join(' · '))}</div><ul class="rows">${b.rows.map((r: any) => {
      if (r.kind === 'subheading') return `<li class="group-head">${esc(r.label)}</li>`;
      const st = c.rows[r.key];
      const min = r.recommended_min ?? null;
      const status = !st ? badge('Unrecorded', 'neutral') : `${st.read_only ? badge('Read only', 'info') + ' ' : ''}${st.no_idea ? badge('No idea', 'warn') + ' ' : ''}${st.reported ? `<b>${st.certified}/${min ?? r.raw_min ?? '—'} certified</b> · ${st.reported} reported` : ''}`;
      return `<li class="row lc-row"><div class="row-main"><div class="row-title">${esc(r.no)}. ${esc(r.label)}</div>
        <div class="row-meta">Recommended minimum: <b>${esc(r.raw_min || '—')}</b>${r.flags?.length ? ' ' + badge('Check against PDF', 'warn') : ''} · ${status}</div>
        ${st ? `<div class="row-meta">${st.entries.filter((e: any) => e.mark === 'encountered').map((e: any) => `<span class="role-chip">${esc(e.encounter_ref)} ${e.certified ? '✓ certified' : 'not certified'}
          ${c.can.certify && !e.certified ? `<label class="small"><input type="checkbox" data-cert="${esc(e.id)}"> certify</label>` : ''}${isResident && !e.certified ? `<button class="link small" data-del="${esc(e.id)}">remove</button>` : ''}</span>`).join(' ')}</div>` : ''}</div>
        ${c.can.log ? `<div class="row-action"><button class="btn btn-ghost" data-log="${esc(r.key)}" data-label="${esc(r.label)}">Log</button></div>` : ''}</li>`;
    }).join('')}</ul></section>`;
  }).join('');
  const sig = (stage: string) => {
    const tpl = (c.signoffs_template as any[]).find((s) => s.stage === stage);
    if (!tpl) return '';
    return `<section class="card"><h3>${esc(tpl.date_label)}</h3><ul class="plain">${tpl.signers.map((label: string, i: number) => {
      const done = (c.signoffs as any[]).find((s) => s.stage === stage && s.slot === i + 1);
      return `<li>${esc(label)}: ${done ? `<b>${esc(done.name)}</b> · ${fmtDate(done.discussed_on)}` : `<button class="btn btn-ghost" data-sign="${stage}|${i + 1}">Sign as ${esc(label)}</button>`}</li>`;
    }).join('')}</ul></section>`;
  };
  ctx.main.innerHTML = `<a class="back" href="javascript:history.back()">← Back</a>
    <section class="card"><h2>${esc(c.title)}</h2><p class="muted">${esc(c.resident)} · ${esc(c.rotation.area)} · ${fmtDate(c.rotation.starts_on)} – ${fmtDate(c.rotation.ends_on)} · ${badge(String(c.review_status).replace(/_/g, ' '), 'warn')}</p>
      <p class="hint">Recommended minima are shown as printed; they are not mandatory rules. Reported = cases you logged; certified = confirmed by an assigned consultant. “Read only” and “No idea” never count as cases.</p>
      <div class="actions">${c.can.certify ? '<button class="btn btn-primary" data-act="certify">Certify ticked entries</button>' : ''}
      <a class="btn" href="print.html#contract=${esc(id)}" target="_blank" rel="noopener">PDF on the original form</a></div></section>
    ${blocks}
    <section class="card"><h3>Additional cases, topics and procedures</h3>${isResident && c.can.log ? `<textarea id="goals" rows="3">${esc(c.additional_goals ?? '')}</textarea><button class="btn" data-act="goals">Save</button>` : `<div class="ro-text">${esc(c.additional_goals ?? '—')}</div>`}</section>
    ${sig('initial')}${sig('final')}`;
  const reload = () => contractScreen(ctx, id);
  ctx.main.querySelectorAll<HTMLElement>('[data-log]').forEach((b) => b.addEventListener('click', () => sheet(`Log: ${b.dataset.label}`, `<form id="lg">
    <div class="choice-row">${[['encountered', '(#) Actually encountered'], ['read_only', '(X) Read only'], ['no_idea', '(⊗) No idea']].map(([v, l], i) =>
      `<label class="pill pill-wide"><input type="radio" name="mark" value="${v}" ${i === 0 ? 'checked' : ''}><span>${l}</span></label>`).join('')}</div>
    <label class="field"><span class="label">Case code (for encountered cases)</span><input name="ref" maxlength="40" pattern="[A-Za-z0-9][A-Za-z0-9._-]{1,39}"></label>
    <label class="field"><span class="label">Date</span><input type="date" name="date"></label><p class="hint privacy">${esc(ID_WARNING)}</p>
    <button class="btn btn-primary btn-block">Save</button></form>`, (root, close) => {
    root.querySelector('#lg')!.addEventListener('submit', async (e) => {
      e.preventDefault(); const f = new FormData(e.target as HTMLFormElement);
      try { await rpc('log_contract_entry', { contract_id: id, row_key: b.dataset.log, mark: f.get('mark'), encounter_ref: f.get('ref') || null, encounter_date: f.get('date') || null }); close(); toast('Logged.'); await reload(); }
      catch (x) { toast((x as Error).message, 'error'); }
    });
  })));
  ctx.main.querySelectorAll<HTMLElement>('[data-del]').forEach((b) => b.addEventListener('click', async () => {
    try { await rpc('remove_contract_entry', { id: b.dataset.del }); await reload(); } catch (x) { toast((x as Error).message, 'error'); }
  }));
  ctx.main.querySelector('[data-act="certify"]')?.addEventListener('click', async () => {
    const ids = Array.from(ctx.main.querySelectorAll<HTMLInputElement>('[data-cert]:checked')).map((i) => i.dataset.cert);
    if (!ids.length) { toast('Tick the entries to certify first.', 'error'); return; }
    try { const out = await rpc('certify_contract_entries', { contract_id: id, entry_ids: ids }); toast(`${out.certified} certified.`); await reload(); } catch (x) { toast((x as Error).message, 'error'); }
  });
  ctx.main.querySelector('[data-act="goals"]')?.addEventListener('click', async () => {
    try { await rpc('update_contract_goals', { contract_id: id, additional_goals: (ctx.main.querySelector('#goals') as HTMLTextAreaElement).value }); toast('Saved.'); } catch (x) { toast((x as Error).message, 'error'); }
  });
  ctx.main.querySelectorAll<HTMLElement>('[data-sign]').forEach((b) => b.addEventListener('click', async () => {
    const [stage, slot] = b.dataset.sign!.split('|');
    try { await rpc('sign_contract', { contract_id: id, stage, slot: Number(slot) }); toast('Signed.'); await reload(); } catch (x) { toast((x as Error).message, 'error'); }
  }));
}

// ---------------------------------------------------------------- DOPS record
export async function dopsScreen(ctx: Ctx) {
  const rid = ctx.params.get('resident') ?? undefined;
  const h = await rpc<any[]>('dops_history', rid ? { resident_id: rid } : {});
  ctx.main.innerHTML = `<h2 class="section-title">DOPS record</h2>
    <p class="hint">Summative assessment needs the four teaching steps first. Only one qualifying summative (every step 7 or better under the proposed rule; mandatory skills without assist) is credited per skill. All attempts are kept.</p>
    ${['mandatory', 'desirable'].map((cat) => `<h3 class="section-title">${cat === 'mandatory' ? 'Mandatory skills' : 'Desirable skills'}</h3><ul class="rows">${h.filter((s) => s.category === cat).map((s) => {
      const q = s.attempts.find((a: any) => a.credited);
      return `<li class="row"><div class="row-main"><div class="row-title">${esc(s.name)} ${q ? badge('Qualifying summative recorded', 'ok') : ''}</div>
        <div class="row-meta">Teaching steps: ${[1, 2, 3, 4].map((n) => s.teaching_steps.some((t: any) => t.step === n) ? `✓${n}` : `○${n}`).join(' ')} · attempts: ${s.attempts.length}</div>
        ${s.attempts.map((a: any) => `<div class="row-meta"><a href="#/item/${esc(a.id)}">${esc(a.request_code)}</a> · ${esc(a.type ?? '—')} · ${a.step_missed ? badge('Step missed — repeat', 'bad') : a.lowest_step != null ? 'lowest step ' + a.lowest_step : esc(a.status)}${a.assistance ? ' · ' + esc(String(a.assistance).replace('_', ' ')) : ''}${a.credited ? ' · credited' : ''}</div>`).join('')}</div></li>`;
    }).join('')}</ul>`).join('')}`;
}

// ---------------------------------------------------------------- MSF: respondent
export async function surveyScreen(ctx: Ctx) {
  const list = await rpc<any[]>('my_surveys');
  const pick = ctx.params.get('i');
  const sv = list.find((s) => s.invitation_id === pick) ?? (list.length === 1 ? list[0] : null);
  if (!sv) {
    ctx.main.innerHTML = `<h2 class="section-title">Feedback surveys</h2>${list.length ? `<ul class="rows">${list.map((s) => `<li class="row"><div class="row-main"><div class="row-title">${esc(s.definition.title)}</div>
      <div class="row-meta">About ${esc(s.subject)} · ${esc(s.period_label)} · closes ${fmtDate(s.closes_on)}</div></div><div class="row-action"><a class="btn btn-primary" href="#/survey?i=${esc(s.invitation_id)}">Answer</a></div></li>`).join('')}</ul>` : empty('No surveys are waiting for you.')}`;
    return;
  }
  const def = sv.definition;
  ctx.main.innerHTML = `<a class="back" href="#/survey">← Surveys</a><section class="card"><h2>${esc(def.title)}</h2><p class="muted">About <b>${esc(sv.subject)}</b> · ${esc(sv.period_label)}</p>
    ${def.instructions.map((i: string) => `<p class="hint">${esc(i)}</p>`).join('')}
    <p class="hint">Your answers are confidential: the person you describe sees only a summary of at least ${''}several respondents, released by an independent reviewer. This system records that you answered (to prevent duplicates), so answers are not anonymous.</p></section>
    <form id="msf">${renderForm({ ...def, fields: [], narrative: [] }, {}, { editable: true }).replace(/<section class="card app-field">[\s\S]*?<\/section>/, '').replace(/<p class="hint privacy">[\s\S]*?<\/p>/, '')}
    <section class="card">${def.narrative.map((n: any) => `<label class="field"><span class="label">${esc(n.label)}</span><textarea name="n:${esc(n.key)}" rows="3" maxlength="2000"></textarea></label>`).join('')}
    <label class="field"><span class="label">Profession/Position${sv.template_code === 'F08-MSF-RES' ? ' <span class="req">required</span>' : ''}</span><input name="profession"></label>
    <p class="hint privacy">${esc(ID_WARNING)} Avoid details that identify you or others.</p>
    <div class="sticky-actions"><button class="btn btn-primary">Submit answers</button></div></section></form>`;
  const form = ctx.main.querySelector('#msf') as HTMLFormElement;
  form.addEventListener('submit', async (e) => {
    e.preventDefault();
    const r = collect(form, {});
    const narrative: Record<string, string> = {};
    form.querySelectorAll<HTMLTextAreaElement>('textarea[name^="n:"]').forEach((t) => { if (t.value.trim()) narrative[t.name.slice(2)] = t.value; });
    Object.entries(r.text ?? {}).forEach(([k, v]) => { if (k.endsWith('.feedback')) narrative[k] = v; });
    try { await rpc('submit_msf', { invitation_id: sv.invitation_id, answers: r.scores ?? {}, narrative, profession_position: (form.querySelector('[name=profession]') as HTMLInputElement).value });
      toast('Thank you — answers submitted.'); ctx.go('#/survey'); } catch (x) { toast((x as Error).message, 'error'); }
  });
}

// ---------------------------------------------------------------- MSF: report (reviewer / subject / officer)
export async function msfScreen(ctx: Ctx, id: string | undefined) {
  const mine = await rpc<any[]>('my_msf');
  if (!id) {
    ctx.main.innerHTML = `<h2 class="section-title">Multi-source feedback</h2>${ctx.ws === 'officer' ? '<button class="btn btn-primary" data-act="new">Set up MSF…</button>' : ''}
      ${mine.length ? `<ul class="rows">${mine.map((m) => `<li class="row"><div class="row-main"><div class="row-title">${m.template_code === 'F18-MSF-FAC' ? 'Faculty MSF' : 'Resident MSF'} — ${esc(m.subject)}</div>
        <div class="row-meta">${esc(m.period_label)} · ${esc(m.status)}${m.i_review ? ' · you are the independent reviewer' : ''}${m.about_me ? ' · about you' : ''}</div></div>
        <div class="row-action"><a class="btn btn-ghost" href="#/msf/${esc(m.id)}">Open</a></div></li>`).join('')}</ul>` : empty('No MSF campaigns visible to you.')}`;
    ctx.main.querySelector('[data-act="new"]')?.addEventListener('click', () => newMsf(ctx));
    return;
  }
  const rep = await rpc('msf_report', { campaign_id: id });
  const items = rep.items ?? [];
  ctx.main.innerHTML = `<a class="back" href="#/msf">← MSF</a><section class="card"><h2>MSF report</h2><p class="muted">${esc(rep.status)} · ${rep.responses} response(s)${rep.invited != null ? ` of ${rep.invited} invited` : ''}</p>
    ${rep.suppressed ? `<p class="state">${esc(rep.reason)}</p>` : ''}${rep.summary === null ? '<p class="hint">Results become visible after the independent reviewer releases them.</p>' : ''}</section>
    ${items.length ? `<section class="card"><h3>Items</h3><table class="simple"><thead><tr><th>Item</th><th>Mean</th><th>Answered</th><th>N/A</th><th>No answer</th></tr></thead><tbody>${items.map((i: any) =>
      `<tr><td>${esc(i.key)}</td><td>${i.mean ?? '—'}</td><td>${i.n_scored}</td><td>${i.n_na}</td><td>${i.n_missing}</td></tr>`).join('')}</tbody></table>
      <p class="hint">Means exclude N/A and unanswered items; those are counted separately, never as zero.</p></section>` : ''}
    ${rep.by_group ? `<section class="card"><h3>By respondent group</h3><ul class="plain">${rep.by_group.map((g: any) => `<li>${esc(g.group)}: ${g.suppressed ? 'too few to show' : g.n + ' responses'}</li>`).join('')}</ul></section>` : ''}
    ${rep.comments ? `<section class="card"><h3>${rep.view === 'reviewer' ? 'Comments — choose which to share (leave out anything identifying)' : 'Comments released by the reviewer'}</h3>
      <ul class="plain">${rep.comments.map((c: any) => `<li>${rep.view === 'reviewer' ? `<label><input type="checkbox" data-c="${esc(c.id)}"> ` : ''}<b>${esc(c.field)}</b>: ${esc(c.text)}${rep.view === 'reviewer' ? '</label>' : ''}</li>`).join('') || '<li class="muted">None</li>'}</ul>
      ${rep.view === 'reviewer' && rep.status !== 'released' ? '<button class="btn btn-primary" data-act="release">Release summary</button>' : ''}</section>` : ''}`;
  ctx.main.querySelector('[data-act="release"]')?.addEventListener('click', async () => {
    const ids = Array.from(ctx.main.querySelectorAll<HTMLInputElement>('[data-c]:checked')).map((i) => i.dataset.c);
    try { await rpc('release_msf', { campaign_id: id, approved_comment_ids: ids }); toast('Released.'); await msfScreen(ctx, id); } catch (x) { toast((x as Error).message, 'error'); }
  });
}

async function newMsf(ctx: Ctx) {
  const people = await rpc<any[]>('admin_people');
  const opt = (filter: (p: any) => boolean) => people.filter(filter).map((p) => `<option value="${esc(p.id)}">${esc(p.full_name)}</option>`).join('');
  await sheet('Set up MSF', `<form id="nm">
    <label class="field"><span class="label">Form</span><select name="template_code"><option value="F08-MSF-RES">Form 8 — about a resident</option><option value="F18-MSF-FAC">Form 18 — about faculty / Chair / Training Officer</option></select></label>
    <label class="field"><span class="label">About</span><select name="subject_id">${opt((p) => p.id !== ctx.me.person.id)}</select></label>
    <label class="field"><span class="label">Capacity (Form 18)</span><select name="subject_capacity"><option value="training_core">Training Core Faculty</option><option value="chair">Chair</option><option value="training_officer">Training Officer</option></select></label>
    <label class="field"><span class="label">Period</span><input name="period_label" required placeholder="M2 2027"></label>
    <label class="field"><span class="label">Closes on</span><input type="date" name="closes_on" required></label>
    <label class="field"><span class="label">Independent reviewer</span><select name="reviewer_id">${opt(() => true)}</select></label>
    <label class="field"><span class="label">Respondents</span><select name="respondents" multiple size="6">${opt(() => true)}</select></label>
    <button class="btn btn-primary btn-block">Create and invite</button></form>`, (root, close) => {
    root.querySelector('#nm')!.addEventListener('submit', async (e) => {
      e.preventDefault(); const f = e.target as HTMLFormElement; const d = Object.fromEntries(new FormData(f)) as any;
      try {
        const c = await rpc('create_msf_campaign', { template_code: d.template_code, subject_id: d.subject_id, subject_capacity: d.subject_capacity,
          period_label: d.period_label, closes_on: d.closes_on, reviewer_id: d.reviewer_id });
        const resp = Array.from((f.elements.namedItem('respondents') as HTMLSelectElement).selectedOptions).map((o) => ({ person_id: o.value, group: 'colleague' }));
        await rpc('invite_msf', { campaign_id: c.id, respondents: resp });
        toast('MSF created and invitations sent.'); close(); await msfScreen(ctx, undefined);
      } catch (x) { toast((x as Error).message, 'error'); }
    });
  });
}
