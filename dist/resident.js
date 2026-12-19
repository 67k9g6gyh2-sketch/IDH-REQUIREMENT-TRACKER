// Resident workspace: Today, My Requirements, Log Activity, Evaluations, Portfolio, request sheet, item view.
import { rpc, newToken, ApiError } from './api.js';
import { esc, fmtDate, fmtDateTime, toast, sheet, empty, statusLabel, actorLabel, badge, outcomeBadge, todayManila } from './dom.js';
import { renderForm } from './form.js';
import { logHub } from './modules.js';
import { todoCard } from './inbox.js';
const ROMAN = ['', 'I', 'II', 'III'];
const REQUESTABLE = { 'F05-MINICEX': 'Mini-CEX', 'F06-CBD': 'Case-Based Discussion (CbD)', 'F10-OMT': 'One-Minute Teacher',
    'F07-DOPS': 'DOPS', 'F03-ORAL': 'Oral examination / OSCE', 'F04-CONF': 'Conference presentation (GR / CMC / M&M)' };
export async function screen(ctx, tab) {
    if (tab === 'today')
        return today(ctx);
    if (tab === 'requirements')
        return requirements(ctx);
    if (tab === 'evaluations')
        return evaluations(ctx);
    if (tab === 'portfolio')
        return portfolio(ctx);
    if (tab === 'log')
        return logActivity(ctx);
    if (tab === 'request')
        return requestSheet(ctx, ctx.params.get('req'), ctx.params.get('template'));
}
function itemRow(it) {
    const tone = it.overdue ? 'bad' : it.next_actor === 'resident' ? 'warn' : it.status === 'acknowledged' ? 'ok' : 'neutral';
    const action = it.kind === 'requirement'
        ? (it.action === 'Request evaluation' ? `<a class="btn btn-primary" href="#/r/request?req=${esc(it.id)}">Request evaluation</a>`
            : it.action === 'Write it' ? `<a class="btn" href="#/r/log?req=${esc(it.id)}">Write it</a>` : `<span class="muted">${esc(actorLabel(it.next_actor))}</span>`)
        : it.action ? `<a class="btn ${it.next_actor === 'resident' ? 'btn-primary' : ''}" href="#/item/${esc(it.id)}">${esc(it.action)}</a>`
            : `<a class="btn btn-ghost" href="#/item/${esc(it.id)}">View</a>`;
    return `<li class="row">
    <div class="row-main">
      <div class="row-title">${esc(it.title)}${it.request_code ? ` <span class="code">${esc(it.request_code)}</span>` : ''}${it.month_no ? ` <span class="code">M${it.month_no}</span>` : ''}</div>
      <div class="row-meta">${it.kind === 'assessment' ? `${badge(statusLabel(it.status), tone)} ${esc(actorLabel(it.next_actor))}${it.evaluator ? ' · ' + esc(it.evaluator) : ''}`
        : `${it.overdue ? badge('Overdue', 'bad') : badge('Due ' + fmtDate(it.due_on), 'info')}${it.rule_status !== 'confirmed' ? ' ' + badge('Draft rule', 'neutral') : ''}`}
        ${it.reason ? `<div class="reason">“${esc(it.reason)}”</div>` : ''}</div>
    </div>
    <div class="row-action">${action}</div></li>`;
}
async function today(ctx) {
    const [h, act] = await Promise.all([rpc('resident_home'), rpc('my_actions').catch(() => ({ items: [] }))]);
    const rot = h.rotation;
    const t = h.progress?.totals ?? {};
    // feedback to acknowledge, corrections and declined requests are on the To do card; requirements stay below
    const onTodo = new Set(act.items.map((a) => a.link));
    const youAct = h.items.filter((i) => (i.next_actor === 'resident' || i.overdue) && !onTodo.has(`#/item/${i.id}`));
    const waiting = h.items.filter((i) => !(i.next_actor === 'resident' || i.overdue));
    ctx.main.innerHTML = `
    <section class="hero card">
      <div><div class="muted">Current rotation</div><h2>${rot ? esc(rot.area) : 'No rotation assigned today'}</h2>
        ${rot ? `<div class="muted">${fmtDate(rot.starts_on)} – ${fmtDate(rot.ends_on)} · Supervisor: ${esc(rot.supervisor ?? 'not named')}</div>` : ''}</div>
      <div class="kpis">
        <div><b>${t.done_so_far ?? t.done_due_to_date ?? 0}/${t.so_far ?? t.due_to_date ?? 0}</b><span>so far</span></div>
        <div><b>${t.done ?? 0}/${t.full_year ?? 0}</b><span>full year</span></div>
        <div><b>${act.items.length + youAct.length}</b><span>need you</span></div>
      </div>
      <div class="actions"><a class="btn btn-primary" href="#/r/request">Request evaluation</a>
        ${rot?.contract_template ? `<button class="btn" data-quicklog="${esc(rot.id)}">＋ Log a case (${esc(rot.area)})</button>` : ''}</div>
    </section>
    ${todoCard(act.items)}
    ${h.reassessments.length ? `<section class="card warn-card"><h3>Reassessment indicated</h3><ul class="plain">${h.reassessments.map((r) => `<li><a href="#/item/${esc(r.id)}">${esc(r.title)} ${esc(r.request_code)}</a> — below MPL 7 (Form 2: repeat until 7 or better)</li>`).join('')}</ul></section>` : ''}
    <section><h2 class="section-title">Requirements you can start <span class="count">${youAct.length}</span></h2>
      ${youAct.length ? `<ul class="rows">${youAct.map(itemRow).join('')}</ul>` : empty('Nothing to start right now.')}</section>
    <section><h2 class="section-title">Waiting on others <span class="count">${waiting.length}</span></h2>
      ${waiting.length ? `<ul class="rows">${waiting.map(itemRow).join('')}</ul>` : empty('No open requests.')}</section>
    <section><h2 class="section-title">Released feedback</h2>
      ${h.released.length ? `<ul class="rows">${h.released.map((r) => `<li class="row"><div class="row-main"><div class="row-title">${esc(r.title)} <span class="code">${esc(r.request_code)}</span></div>
        <div class="row-meta">Released ${fmtDateTime(r.released_at)} ${r.acknowledged ? badge('Acknowledged', 'ok') : badge('Not yet acknowledged', 'warn')}</div></div>
        <div class="row-action"><a class="btn btn-ghost" href="#/item/${esc(r.id)}">Open</a></div></li>`).join('')}</ul>` : empty('No feedback released yet.')}</section>`;
    ctx.main.querySelector('[data-quicklog]')?.addEventListener('click', async (e) => {
        try {
            const out = await rpc('open_contract', { rotation_id: e.currentTarget.dataset.quicklog });
            ctx.go(`#/contract/${out.id}?log=1`);
        }
        catch (x) {
            toast(x.message, 'error');
        }
    });
}
async function requirements(ctx) {
    const h = await rpc('resident_home');
    const p = h.progress;
    ctx.main.innerHTML = `<h2 class="section-title">My Requirements</h2>
    <p class="hint">Counts are completed / applicable. “Due to date” covers months already ended; exemptions are excluded with their reasons. Rules marked draft await departmental confirmation.</p>
    <section class="card"><h3>By requirement</h3><ul class="bars">${p.by_rule.map((r) => `<li>
      <div class="bar-label">${esc(r.label)} ${r.rule_status !== 'confirmed' ? badge(r.rule_status === 'unresolved' ? 'Unresolved' : 'Draft rule', 'neutral') : ''}</div>
      <div class="bar" role="img" aria-label="${r.done} of ${r.full_year} completed"><span style="width:${r.full_year ? (100 * r.done / r.full_year) : 0}%"></span></div>
      <div class="bar-nums"><b>${r.done}/${r.due_to_date}</b> due to date · ${r.done}/${r.full_year} full year${r.exempt ? ` · ${r.exempt} exempt` : ''}</div></li>`).join('') || '<li>No requirements generated yet.</li>'}</ul></section>
    <section class="card"><h3>By training month</h3><div class="months">${p.by_month.map((m) => `<div class="month ${m.done === m.applicable ? 'done' : ''}"><b>M${m.month_no}</b><span>${m.done}/${m.applicable}</span></div>`).join('')}</div></section>`;
}
async function evaluations(ctx) {
    const h = await rpc('resident_home');
    const items = h.items.filter((i) => i.kind === 'assessment');
    ctx.main.innerHTML = `<h2 class="section-title">Evaluations</h2>
    <a class="btn btn-primary" href="#/r/request">Request evaluation</a>
    ${items.length ? `<ul class="rows">${items.map(itemRow).join('')}</ul>` : empty('No open evaluations.')}
    <h3 class="section-title">Recently released</h3>
    ${h.released.length ? `<ul class="rows">${h.released.map((r) => `<li class="row"><div class="row-main"><div class="row-title">${esc(r.title)} <span class="code">${esc(r.request_code)}</span></div><div class="row-meta">${fmtDateTime(r.released_at)}</div></div><div class="row-action"><a class="btn btn-ghost" href="#/item/${esc(r.id)}">Open</a></div></li>`).join('')}</ul>` : empty('Nothing released yet.')}`;
}
async function portfolio(ctx) {
    const h = await rpc('resident_home');
    ctx.main.innerHTML = `<h2 class="section-title">Portfolio</h2>
    <section class="card"><h3>${esc(h.resident.full_name)}</h3><p class="muted">Code ${esc(h.resident.resident_code)} · YL ${ROMAN[h.resident.year_level] ?? '—'}</p>
    <p>Released, signed evaluations with their source form references and signatures.</p>
    <div class="actions"><a class="btn" href="print.html#portfolio=${esc(h.resident.id)}" target="_blank" rel="noopener">Printable portfolio (unofficial draft)</a><a class="btn btn-ghost" href="#/dops">DOPS record</a></div></section>
    <ul class="rows">${h.released.map((r) => `<li class="row"><div class="row-main"><div class="row-title">${esc(r.title)}</div><div class="row-meta">${esc(r.request_code)} · ${fmtDate(r.released_at)}</div></div><div class="row-action"><a class="btn btn-ghost" href="#/item/${esc(r.id)}">Open</a></div></li>`).join('') || '<li>' + empty('No signed records yet.') + '</li>'}</ul>`;
}
async function logActivity(ctx) { return logHub(ctx); }
// One tap from a requirement: everything known is prefilled; the resident picks the evaluator and adds a case code.
export async function requestSheet(ctx, reqId, templateCode) {
    const [home, evaluators] = await Promise.all([rpc('resident_home'), rpc('eligible_evaluators', { on: todayManila() })]);
    const req = reqId ? home.items.find((i) => i.kind === 'requirement' && i.id === reqId) : null;
    const tpl = req?.template_code ?? templateCode ?? 'F05-MINICEX';
    const sorted = [...evaluators].sort((a, b) => Number(b.is_rotation_supervisor) - Number(a.is_rotation_supervisor));
    const dopsSkills = tpl === 'F07-DOPS' ? (await rpc('get_template', { code: 'F07-DOPS' }).catch(() => null))?.definition?.skills ?? [] : [];
    ctx.main.innerHTML = `<h2 class="section-title">Request evaluation</h2>
    <form class="card" id="reqform" novalidate>
      <dl class="prefill">
        <div><dt>Resident</dt><dd>${esc(home.resident.full_name)}</dd></div>
        <div><dt>Year level</dt><dd>YL ${ROMAN[home.resident.year_level] ?? '—'}</dd></div>
        <div><dt>Rotation</dt><dd>${esc(home.rotation?.area ?? 'None today')}</dd></div>
        <div><dt>Requirement</dt><dd>${req ? `${esc(req.title)} · M${req.month_no} · due ${fmtDate(req.due_on)}` : 'Not linked to a monthly requirement'}</dd></div>
      </dl>
      <label class="field"><span class="label">Form</span><select name="template" ${req ? 'disabled' : ''}>${Object.entries(REQUESTABLE).map(([c, l]) => `<option value="${c}" ${c === tpl ? 'selected' : ''}>${esc(l)}</option>`).join('')}</select></label>
      ${tpl === 'F07-DOPS' ? `<label class="field"><span class="label">Procedure</span><select name="skill" required><option value="">Choose…</option>${dopsSkills.map((s) => `<option value="${esc(s.key)}">${esc(s.skill_name)} (${s.category})</option>`).join('')}</select></label>` : ''}
      <fieldset class="field"><legend class="label">Evaluator</legend>
        ${sorted.length ? sorted.map((e, i) => `<label class="radio-card"><input type="radio" name="evaluator" value="${esc(e.id)}" ${i === 0 ? 'checked' : ''}>
          <span><b>${esc(e.full_name)}</b>${e.is_rotation_supervisor ? ' ' + badge('Rotation supervisor', 'info') : ''}<small>${esc(e.display_title ?? '')}</small></span></label>`).join('')
        : '<p class="state state-error">No evaluator is assigned to you today. Ask the Training Officer to assign one.</p>'}
      </fieldset>
      <label class="field"><span class="label">Date of encounter</span><input type="date" name="date" value="${todayManila()}" max="${todayManila()}" required></label>
      <label class="field"><span class="label">Case code (de-identified)</span><input name="ref" pattern="[A-Za-z0-9][A-Za-z0-9._-]{1,39}" maxlength="40" placeholder="e.g. W-2612-07" autocomplete="off">
        <small class="hint">Use your own opaque code. Never a patient name, chart or hospital number.</small></label>
      ${tpl === 'F06-CBD' ? `<label class="field"><span class="label">Case codes you propose (the evaluator selects one)</span><input name="cases" placeholder="e.g. W-01, W-02, W-03" maxlength="200"></label>` : ''}
      <label class="field"><span class="label">Note for the evaluator (optional)</span><textarea name="note" rows="3" maxlength="1000" placeholder="${tpl === 'F06-CBD' ? 'List the case codes you propose for discussion' : 'Context, without identifying details'}"></textarea>
        <small class="hint privacy">Do not write identifying patient details.</small></label>
      <p class="form-error" role="alert" hidden></p>
      <div class="sticky-actions"><a class="btn btn-ghost" href="#/r/today">Cancel</a><button class="btn btn-primary" type="submit" ${sorted.length ? '' : 'disabled'}>Send request</button></div>
    </form>`;
    const form = ctx.main.querySelector('#reqform');
    const err = form.querySelector('.form-error');
    form.querySelector('select[name=template]')?.addEventListener('change', (e) => { ctx.go(`#/r/request?template=${e.target.value}`); });
    const token = newToken(); // kept for this screen: double taps and retries never create a second request
    form.addEventListener('submit', async (e) => {
        e.preventDefault();
        const f = new FormData(form);
        const ref = String(f.get('ref') || '').trim();
        if (ref && !/^[A-Za-z0-9][A-Za-z0-9._-]{1,39}$/.test(ref)) {
            err.textContent = 'Case code: 2–40 letters, digits, dot, dash or underscore.';
            err.hidden = false;
            return;
        }
        const btn = form.querySelector('button[type=submit]');
        btn.disabled = true;
        btn.textContent = 'Sending…';
        try {
            const out = await rpc('request_assessment', { requirement_id: req?.id ?? null, template_code: req ? undefined : String(f.get('template') || tpl),
                evaluator_id: f.get('evaluator'), encounter_date: f.get('date'), encounter_ref: ref || null, resident_note: String(f.get('note') || '') || null,
                skill_key: f.get('skill') || null, client_token: token });
            const cases = String(f.get('cases') || '').split(/[,\s]+/).filter(Boolean);
            if (cases.length && !out.duplicate)
                await rpc('propose_cases', { id: out.id, row_version: out.row_version, cases });
            toast(`Request ${out.request_code} sent.`);
            ctx.go(`#/item/${out.id}`);
        }
        catch (x) {
            err.textContent = x.message;
            err.hidden = false;
            btn.disabled = false;
            btn.textContent = 'Send request';
        }
    });
}
// Resident's (or anyone's) view of one evaluation: status, who acts next, released feedback, acknowledgement.
export async function item(ctx, id) {
    const a = await rpc('get_assessment', { id });
    const def = a.template.definition;
    const v = a.versions[a.versions.length - 1];
    ctx.main.innerHTML = `
    <a class="back" href="javascript:history.back()">← Back</a>
    <section class="card">
      <div class="title-row"><h2>${esc(def.title)}</h2><span class="code">${esc(a.request_code)}</span></div>
      <p class="muted">${esc(def.printed_label ?? '')} · template v${a.template.version} (${esc(String(a.template.review_status).replace(/_/g, ' '))})</p>
      <div class="status-line">${badge(statusLabel(a.status), a.next_actor === 'resident' ? 'warn' : 'neutral')} <b>${esc(actorLabel(a.next_actor))}</b> ${outcomeBadge(a.outcome)}</div>
      <dl class="prefill">
        <div><dt>Resident</dt><dd>${esc(a.resident.full_name)} · YL ${ROMAN[a.year_level] ?? '—'}</dd></div>
        <div><dt>Evaluator</dt><dd>${esc(a.evaluator.full_name)}</dd></div>
        <div><dt>Rotation</dt><dd>${esc(a.rotation?.area ?? '—')}</dd></div>
        <div><dt>Encounter</dt><dd>${esc(a.encounter_ref ?? '—')} · ${fmtDate(a.encounter_date)}</dd></div>
        ${a.requirement ? `<div><dt>Requirement</dt><dd>${esc(a.requirement.label)} M${a.requirement.month_no} (${esc(statusLabel(a.requirement.status))})</dd></div>` : ''}
      </dl>
      ${a.return_reason && a.status === 'returned' ? `<p class="reason">Returned: “${esc(a.return_reason)}”</p>` : ''}
      ${a.decline_reason ? `<p class="reason">Declined: “${esc(a.decline_reason)}”</p>` : ''}
      <div class="actions">
        ${a.can.edit || a.can.respond ? `<a class="btn btn-primary" href="#/evaluate/${esc(a.id)}">Open evaluation</a>` : ''}
        ${a.can.resident_edit ? `<button class="btn btn-primary" data-act="edit">Correct and resend</button>` : ''}
        ${a.can.cancel ? `<button class="btn btn-ghost" data-act="cancel">Cancel request</button>` : ''}
        ${a.status === 'declined' && a.resident.id === ctx.me.person.id ? `<a class="btn btn-primary" href="#/r/request?template=${esc(a.template_code)}">Choose another evaluator</a>` : ''}
        ${a.versions.length ? `<a class="btn ${a.next_actor === 'resident' ? 'btn-ghost' : 'btn-primary'}" href="print.html#form=${esc(a.id)}" target="_blank" rel="noopener">PDF on the original form</a>
        <a class="btn btn-ghost" href="print.html#${esc(a.id)}" target="_blank" rel="noopener">Summary print</a>` : ''}
      </div>
    </section>
    ${v ? `<section class="card"><h3>Signed record — version ${v.version}</h3><p class="muted">Signed ${fmtDateTime(v.signed_at)}${v.correction_reason ? ` · correction: “${esc(v.correction_reason)}”` : ''}</p>
      ${renderForm(def, v.responses, { editable: false, skill: a.skill_key })}
      <h4>Signatures</h4><ul class="plain">${a.signatures.filter((s) => s.version === v.version).map((s) => `<li>${esc(s.kind === 'acknowledgement' ? 'Acknowledged by' : 'Signed by')} <b>${esc(s.name)}</b> (${esc(s.role)}) · ${fmtDateTime(s.signed_at)}</li>`).join('')}</ul>
      ${a.can.acknowledge ? `<div class="sticky-actions"><p class="hint">Acknowledgement means you received this feedback. It does not mean you agree.</p><button class="btn btn-primary" data-act="ack">Acknowledge receipt</button></div>` : ''}
    </section>` : `<section class="card"><p class="muted">Scores and feedback appear here once the evaluator signs and releases them.</p></section>`}
    <details class="card"><summary>History</summary><ol class="timeline">${a.events.map((e) => `<li><b>${esc(e.action)}</b> · ${fmtDateTime(e.at)}${e.by ? ' · ' + esc(e.by) : ''}${e.note ? ` — ${esc(e.note)}` : ''}</li>`).join('')}</ol></details>`;
    ctx.main.querySelector('[data-act="ack"]')?.addEventListener('click', async (e) => {
        e.currentTarget.disabled = true;
        try {
            await rpc('acknowledge', { id: a.id, row_version: a.row_version });
            toast('Acknowledged.');
            await item(ctx, id);
        }
        catch (x) {
            toast(x.message, 'error');
            if (x instanceof ApiError && x.conflict)
                await item(ctx, id);
        }
    });
    ctx.main.querySelector('[data-act="cancel"]')?.addEventListener('click', async () => {
        if (!confirm('Cancel this request?'))
            return;
        try {
            await rpc('cancel_request', { id: a.id, row_version: a.row_version });
            toast('Request cancelled.');
            ctx.go('#/r/today');
        }
        catch (x) {
            toast(x.message, 'error');
        }
    });
    ctx.main.querySelector('[data-act="edit"]')?.addEventListener('click', () => sheet('Correct and resend', `
    <form id="fix"><label class="field"><span class="label">Case code</span><input name="ref" value="${esc(a.encounter_ref ?? '')}" maxlength="40"></label>
    <label class="field"><span class="label">Date of encounter</span><input type="date" name="date" value="${esc(a.encounter_date ?? '')}"></label>
    <label class="field"><span class="label">Note</span><textarea name="note" rows="3" maxlength="1000">${esc(a.resident_note ?? '')}</textarea></label>
    <p class="hint privacy">Do not write identifying patient details.</p><button class="btn btn-primary btn-block">Resend</button></form>`, (root, close) => {
        root.querySelector('#fix').addEventListener('submit', async (e) => {
            e.preventDefault();
            const f = new FormData(e.target);
            try {
                await rpc('update_request', { id: a.id, row_version: a.row_version, encounter_ref: f.get('ref'), encounter_date: f.get('date'), resident_note: f.get('note') });
                toast('Sent back to the evaluator.');
                close();
                await item(ctx, id);
            }
            catch (x) {
                toast(x.message, 'error');
            }
        });
    }));
}
export async function notifications() {
    const list = await rpc('my_notifications').catch(() => []);
    await sheet('Notifications', list.length ? `<ul class="rows">${list.map((n) => `<li class="row ${n.read ? '' : 'unread'}"><div class="row-main">
    <div class="row-title">${esc(n.title)}</div><div class="row-meta">${fmtDateTime(n.created_at)}</div></div>
    ${n.link ? `<div class="row-action"><a class="btn btn-ghost" href="${esc(n.link)}" data-close>Open</a></div>` : ''}</li>`).join('')}</ul>` : empty('No notifications.'), () => { rpc('mark_notifications_read').catch(() => undefined); document.querySelector('.topbar .dot')?.setAttribute('hidden', ''); });
}
