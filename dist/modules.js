// Reflection and self-assessment (resident-authored), reviewer screen, learning contracts, DOPS record, MSF surveys
// (respondent), MSF reports (independent reviewer / released summary) and MSF set-up for officers.
import { rpc, newToken } from './api.js';
import { esc, fmtDate, fmtDateTime, fmtTime, toast, sheet, empty, badge, todayManila } from './dom.js';
import { renderForm, collect } from './form.js';
const backToLog = (ctx) => (location.hash === '#/r/log' ? logHub(ctx) : ctx.go('#/r/log'));
const ID_WARNING = 'Do not write patient names, chart or hospital numbers, addresses or other identifying details.';
// ---------------------------------------------------------------- resident: Log Activity hub
export async function logHub(ctx) {
    const [subs, home, contracts, surveys] = await Promise.all([rpc('list_submissions', { role: 'mine' }), rpc('resident_home'),
        rpc('my_contracts', { resident_id: ctx.me.person.id }), rpc('my_surveys')]);
    const reqId = ctx.params.get('req');
    const req = reqId ? home.items.find((i) => i.id === reqId) : null;
    if (req && (req.template_code === 'F11-REFLECT' || req.template_code === 'F09-SELF'))
        return writeSubmission(ctx, null, req.template_code, req);
    const open = ctx.params.get('open');
    if (open)
        return writeSubmission(ctx, subs.find((s) => s.id === open) ?? null, null, null);
    ctx.main.innerHTML = `<h2 class="section-title">Log Activity</h2>
    <div class="actions"><button class="btn btn-primary" data-new="F11-REFLECT">New reflection paper</button><button class="btn" data-new="F09-SELF">New self-assessment</button>
      ${home.rotation?.contract_template ? `<button class="btn" data-contract="${esc(home.rotation.id)}">Learning contract — ${esc(home.rotation.area)}</button>` : ''}
      <a class="btn" href="#/dops">DOPS record</a></div>
    ${surveys.length ? `<section class="card warn-card"><h3>Feedback surveys to answer</h3><a class="btn btn-primary" href="#/survey">Answer ${surveys.length} survey(s)</a></section>` : ''}
    <h3 class="section-title">Reflections and self-assessments</h3>
    ${subs.length ? `<ul class="rows">${subs.map((s) => `<li class="row"><div class="row-main"><div class="row-title">${esc(s.title)}</div>
      <div class="row-meta">${badge(s.status === 'reviewed' ? 'Reviewed' : s.status === 'submitted' ? 'With reviewer' : s.status === 'returned' ? 'Returned to you' : 'Draft', s.status === 'reviewed' ? 'ok' : s.status === 'returned' || s.status === 'draft' ? 'warn' : 'neutral')} ${s.reviewer ? '· ' + esc(s.reviewer) : ''} · updated ${fmtDateTime(s.updated_at)}</div></div>
      <div class="row-action"><a class="btn ${s.status === 'draft' || s.status === 'returned' ? 'btn-primary' : 'btn-ghost'}" href="#/r/log?open=${esc(s.id)}">${s.status === 'reviewed' && !s.acknowledged_at ? 'Read feedback' : 'Open'}</a></div></li>`).join('')}</ul>` : empty('Nothing written yet.')}
    <h3 class="section-title">Learning contracts</h3>
    ${contracts.length ? `<ul class="rows">${contracts.map((c) => `<li class="row"><div class="row-main"><div class="row-title">${esc(c.area)}</div><div class="row-meta">${fmtDate(c.starts_on)} – ${fmtDate(c.ends_on)} · ${esc(c.status.replace('_', ' '))}</div></div>
      <div class="row-action"><a class="btn btn-ghost" href="#/contract/${esc(c.id)}">Open</a></div></li>`).join('')}</ul>` : empty('No learning contract opened yet.')}`;
    ctx.main.querySelectorAll('[data-new]').forEach((b) => b.addEventListener('click', () => writeSubmission(ctx, null, b.dataset.new, null)));
    ctx.main.querySelector('[data-contract]')?.addEventListener('click', async (e) => {
        try {
            const out = await rpc('open_contract', { rotation_id: e.currentTarget.dataset.contract });
            ctx.go(`#/contract/${out.id}`);
        }
        catch (x) {
            toast(x.message, 'error');
        }
    });
}
async function writeSubmission(ctx, sub, code, req) {
    const tcode = sub?.template_code ?? code;
    const tpl = await rpc('get_template', { code: tcode });
    const def = tpl.definition;
    let id = sub?.id ?? null;
    let rv = sub?.row_version ?? 0;
    const token = newToken();
    let content = sub?.content ?? {};
    const editable = !sub || sub.status === 'draft' || sub.status === 'returned';
    const reviewers = editable ? await rpc('eligible_evaluators', {}) : [];
    const review = sub?.review;
    const bodyFor = () => tcode === 'F11-REFLECT' ? `
      <details class="card"><summary>What makes a good reflection (PCP OBE manual p. 49)</summary><ol>${def.resident_guide.map((g) => `<li>${esc(g)}</li>`).join('')}</ol>
        ${def.instructions.slice(0, 2).map((i) => `<p class="hint">${esc(i)}</p>`).join('')}</details>
      <section class="card"><label class="field"><span class="label">Title</span><input name="title" maxlength="120" value="${esc(content.title ?? '')}" ${editable ? '' : 'disabled'}></label>
      <label class="field"><span class="label">Reflection paper</span><textarea name="paper" rows="14" maxlength="20000" ${editable ? '' : 'disabled'}>${esc(content.paper ?? '')}</textarea></label>
      <p class="hint privacy">${esc(ID_WARNING)}</p></section>`
        : `<form id="selfform">${renderForm({ ...def, narrative: [], fields: [] }, content, { editable })}</form>
      <section class="card">${def.narrative.filter((n) => n.owner === 'resident').map((n) => editable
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
    const body = ctx.main.querySelector('#sub-body');
    const state = ctx.main.querySelector('.save-state');
    let timer, dirty = false;
    const gather = () => {
        if (tcode === 'F11-REFLECT')
            return { title: body.querySelector('[name=title]').value, paper: body.querySelector('[name=paper]').value };
        const r = collect(body.querySelector('#selfform'), {});
        const text = {};
        body.querySelectorAll('section textarea[name^="t:"]').forEach((t) => { if (t.value.trim())
            text[t.name.slice(2)] = t.value; });
        delete r.next_step;
        return { ...(r.scores ? { scores: r.scores } : {}), ...(Object.keys(text).length ? { text } : {}) };
    };
    // saves run one at a time, so a slow first save can never race a later one
    let chain = Promise.resolve(true);
    const save = () => (chain = chain.then(saveNow, saveNow));
    const saveNow = async () => {
        content = gather();
        state.textContent = 'Saving…';
        state.classList.remove('bad');
        try {
            const out = await rpc('save_submission', id ? { id, row_version: rv, content, title: content.title } :
                { template_code: tcode, client_token: token, content, title: content.title ?? (tcode === 'F09-SELF' ? 'Self-assessment' : null), requirement_id: req?.id ?? null });
            id = out.id;
            rv = out.row_version;
            dirty = false;
            state.textContent = `Saved ${fmtTime(out.saved_at ?? new Date())}`;
            return true;
        }
        catch (x) {
            state.textContent = `Not saved: ${x.message}`;
            state.classList.add('bad');
            return false;
        }
    };
    body.addEventListener('input', () => { dirty = true; state.textContent = 'Unsaved changes'; window.clearTimeout(timer); timer = window.setTimeout(save, 1500); });
    body.addEventListener('change', () => { dirty = true; window.clearTimeout(timer); timer = window.setTimeout(save, 800); });
    ctx.main.querySelector('[data-act="submit"]').addEventListener('click', async () => {
        if ((dirty || !id) && !(await save()))
            return;
        const eligible = tcode === 'F09-SELF' ? reviewers : reviewers;
        await sheet('Submit for review', `<form id="sub">${eligible.map((e, i) => `<label class="radio-card"><input type="radio" name="rv" value="${esc(e.id)}" ${i === 0 ? 'checked' : ''}><span><b>${esc(e.full_name)}</b><small>${esc(e.display_title ?? '')}</small></span></label>`).join('') || '<p>No reviewer is assigned to you.</p>'}
      ${tcode === 'F09-SELF' ? '<p class="hint">Form 9 is discussed with and signed by Training Core Faculty.</p>' : ''}
      <button class="btn btn-primary btn-block">Submit</button></form>`, (root, close) => {
            root.querySelector('#sub').addEventListener('submit', async (e) => {
                e.preventDefault();
                try {
                    await rpc('submit_submission', { id, row_version: rv, reviewer_id: new FormData(e.target).get('rv') });
                    close();
                    toast('Submitted.');
                    await backToLog(ctx);
                }
                catch (x) {
                    toast(x.message, 'error');
                }
            });
        });
    });
}
// ---------------------------------------------------------------- reviewer: one submission
export async function reviewScreen(ctx, id) {
    const list = await rpc('list_submissions', {});
    const s = list.find((x) => x.id === id);
    if (!s) {
        ctx.main.innerHTML = empty('Submission not found or not assigned to you.');
        return;
    }
    const def = (await rpc('get_template', { code: s.template_code })).definition;
    ctx.main.innerHTML = `<a class="back" href="#/e/queue?tab=reviews">← Queue</a>
    <section class="card"><h2>${esc(def.title)}</h2><p class="muted">${esc(s.resident)} · submitted ${fmtDateTime(s.submitted_at)}</p></section>
    <section class="card">${s.template_code === 'F11-REFLECT' ? `<h3>${esc(s.content.title ?? 'Reflection')}</h3><div class="ro-text">${esc(s.content.paper ?? '')}</div>`
        : renderForm({ ...def, narrative: def.narrative.filter((n) => n.owner === 'resident') }, s.content, { editable: false })}</section>
    ${s.status === 'submitted' && s.is_reviewer ? `<form id="rev">${s.template_code === 'F11-REFLECT' ? renderForm({ ...def, narrative: [] }, {}, { editable: true }).replace(/<section class="card app-field">[\s\S]*?<\/section>/, '')
        : `<section class="card"><label class="field"><span class="label">Feedback of discussion with training core faculty:</span><textarea name="t:tcf_feedback" rows="4"></textarea></label></section>`}
      <section class="card"><label class="check"><input type="checkbox" id="attest"> <span>I reviewed this and discussed it with the resident. Signed as <b>${esc(ctx.me.person.full_name)}</b>.</span></label>
      <div class="actions"><button class="btn btn-ghost" type="button" data-act="return">Return for revision…</button><button class="btn btn-primary">Sign review</button></div></section></form>` : ''}`;
    const form = ctx.main.querySelector('#rev');
    form?.addEventListener('submit', async (e) => {
        e.preventDefault();
        if (!form.querySelector('#attest').checked) {
            toast('Tick the attestation to sign.', 'error');
            return;
        }
        const r = collect(form, {});
        delete r.next_step;
        try {
            await rpc('review_submission', { id, row_version: s.row_version, attest: true, review: r });
            toast('Review signed.');
            ctx.go('#/e/queue?tab=reviews');
        }
        catch (x) {
            toast(x.message, 'error');
        }
    });
    ctx.main.querySelector('[data-act="return"]')?.addEventListener('click', async () => {
        const reason = prompt('What should the resident revise?');
        if (!reason)
            return;
        try {
            await rpc('review_submission', { id, row_version: s.row_version, decision: 'return', reason });
            toast('Returned.');
            ctx.go('#/e/queue');
        }
        catch (x) {
            toast(x.message, 'error');
        }
    });
}
// ---------------------------------------------------------------- learning contract
export async function contractScreen(ctx, id) {
    let c = await rpc('get_contract', { id });
    const isResident = c.resident_id === ctx.me.person.id;
    const rows = [];
    for (const blk of c.blocks) {
        if (blk.type !== 'case_table')
            continue;
        let group = '';
        for (const r of blk.rows) {
            if (r.kind === 'subheading')
                group = r.label;
            else
                rows.push({ key: r.key, no: r.no, label: r.label, min: r.recommended_min ?? null, raw_min: r.raw_min ?? '', flags: r.flags, group });
        }
    }
    const stKey = `idh-lc:${id}`;
    let st = { q: '', f: 'all' };
    try {
        st = { ...st, ...JSON.parse(sessionStorage.getItem(stKey) || '{}') };
    }
    catch { /* default */ }
    const saveSt = () => { try {
        sessionStorage.setItem(stKey, JSON.stringify(st));
    }
    catch { /* ignore */ } };
    const pending = () => Object.values(c.rows).reduce((n, r) => n + (r.reported - r.certified), 0);
    const words = (q) => q.toLowerCase().split(/\s+/).filter(Boolean);
    const matches = (r, q) => words(q).every((w) => `${r.no} ${r.label} ${r.group}`.toLowerCase().includes(w));
    const minOf = (r) => r.min ?? (Number.parseInt(r.raw_min, 10) || null);
    function rowHtml(r) {
        const s = c.rows[r.key];
        const min = minOf(r);
        const rep = s?.reported ?? 0;
        const cert = s?.certified ?? 0;
        const pct = min ? Math.min(100, Math.round((rep / min) * 100)) : rep ? 100 : 0;
        return `<li class="lc-row${min && rep >= min ? ' met' : ''}" data-key="${esc(r.key)}">
      <button class="lc-main" data-detail="${esc(r.key)}" aria-label="Details for ${esc(r.label)}">
        <span class="lc-title">${esc(r.no)}. ${esc(r.label)}${r.flags?.length ? ' <span class="badge badge-warn">check PDF</span>' : ''}</span>
        <span class="lc-meta"><b>${rep}</b>/${min ?? '—'} logged · ${cert} ✓${rep > cert ? ` · <span class="pend">${rep - cert} to certify</span>` : ''}${s?.read_only ? ' · read' : ''}${s?.no_idea ? ' · no idea' : ''}</span>
        <span class="lc-bar" aria-hidden="true"><span style="width:${pct}%"></span></span>
      </button>
      ${c.can.log ? `<button class="btn lc-plus" data-plus="${esc(r.key)}" aria-label="Log one case for ${esc(r.label)}">＋1</button>` : ''}</li>`;
    }
    function listHtml() {
        const q = st.q.trim();
        const pick = rows.filter((r) => {
            const s = c.rows[r.key];
            const min = minOf(r);
            const rep = s?.reported ?? 0;
            if (q && !matches(r, q))
                return false;
            if (st.f === 'none')
                return !s;
            if (st.f === 'below')
                return min != null && rep < min;
            if (st.f === 'pending')
                return !!s && s.reported > s.certified;
            if (st.f === 'logged')
                return !!s;
            return true;
        });
        if (!pick.length)
            return empty(q ? `No rows match “${q}”.` : 'No rows in this view.');
        let last = '';
        const out = [];
        for (const r of pick) {
            if (!q && r.group && r.group !== last) {
                out.push(`<li class="group-head">${esc(r.group)}</li>`);
                last = r.group;
            }
            out.push(rowHtml(r));
        }
        return `<ul class="lc-list">${out.join('')}</ul>`;
    }
    function signHtml() {
        const lines = c.open_lines;
        const done = c.signoffs;
        const tpl = c.signoffs_template;
        const stage = c.status === 'open' ? 'initial' : c.status === 'initial_signed' ? 'final' : null;
        return `<section class="card"><h3>Sign-off</h3>
      ${tpl.map((t) => `<div class="signoff"><b>${t.stage === 'initial' ? 'Initial discussion (start of rotation)' : 'Final discussion (end of rotation)'}</b>
        <ul class="plain">${t.signers.map((label, i) => {
            const d = done.find((x) => x.stage === t.stage && x.slot === i + 1);
            const open = lines.find((l) => l.stage === t.stage && l.slot === i + 1);
            const earlier = lines.some((l) => l.stage === t.stage && l.slot < i + 1 && l.slot <= 2);
            return `<li>${esc(label)}: ${d ? `<b>${esc(d.name)}</b> · ${fmtDate(d.discussed_on)}`
                : open && open.mine && !earlier ? `<button class="btn btn-primary" data-sign="${t.stage}|${i + 1}">Sign as ${esc(label)}</button>`
                    : open && open.mine ? `<span class="muted">after ${esc(t.signers[0])}${i + 1 > 2 ? ' and ' + esc(t.signers[1]) : ''}</span>`
                        : `<span class="muted">${t.stage === 'final' && stage === 'initial' ? 'after the initial discussion' : t.stage === 'final' && !open && c.status === 'initial_signed' ? `opens ${fmtDate(c.final_opens_on)}` : 'waiting'}</span>`}</li>`;
        }).join('')}</ul></div>`).join('')}</section>`;
    }
    const p = () => c.progress ?? { rows: rows.length, rows_met: 0, cases: 0, entries: 0, certified: 0 };
    const FILTERS = [['all', 'All'], ['none', 'Not yet'], ['below', 'Below minimum'], ['pending', 'To certify'], ['logged', 'Logged']];
    const draw = () => {
        const pr = p();
        ctx.main.innerHTML = `<a class="back" href="javascript:history.back()">← Back</a>
    <section class="card lc-head"><h2>${esc(c.title)}</h2>
      <p class="muted">${esc(c.resident)} · ${esc(c.rotation.area)} · ${fmtDate(c.rotation.starts_on)} – ${fmtDate(c.rotation.ends_on)} · ${badge(c.status === 'final_signed' ? 'Completed' : c.status === 'initial_signed' ? 'In progress' : 'Open', c.status === 'final_signed' ? 'ok' : 'info')}</p>
      <div class="lc-stats"><div><b>${pr.rows_met}/${pr.rows}</b><span>rows at minimum</span></div><div><b>${pr.cases}</b><span>cases</span></div>
        <div><b>${pr.certified}/${pr.entries}</b><span>certified</span></div></div>
      <div class="lc-bar big" aria-hidden="true"><span style="width:${pr.rows ? Math.round((pr.rows_met / pr.rows) * 100) : 0}%"></span></div>
      <div class="actions">${c.can.log ? '<button class="btn btn-primary" data-act="logcase">＋ Log a case</button>' : ''}
        ${c.can.certify && pending() ? `<button class="btn btn-primary" data-act="certall">Certify all ${pending()}</button>` : ''}
        <a class="btn btn-ghost" href="print.html#contract=${esc(id)}" target="_blank" rel="noopener">PDF on the original form</a></div>
      <p class="hint">Tap <b>＋1</b> to log a case on a row (case code and today’s date are filled in), or <b>Log a case</b> to put one case on several rows.
        Recommended minima are printed guidance, not rules. Reported = logged; ✓ = certified by an assigned consultant. “Read only” and “No idea” never count as cases.</p></section>
    ${c.can.log || c.signoffs.length || c.open_lines.some((l) => l.mine) ? signHtml() : ''}
    <div class="lc-tools"><input type="search" class="lc-search" placeholder="Search rows (e.g. pneumonia, chest pain)" value="${esc(st.q)}" aria-label="Search rows">
      <div class="segmented small">${FILTERS.map(([k, l]) => `<button type="button" class="${st.f === k ? 'active' : ''}" data-f="${k}">${l}</button>`).join('')}</div></div>
    <section class="lc-rows" aria-live="polite">${listHtml()}</section>
    <details class="card"><summary>Additional cases, topics and procedures</summary>${isResident && c.can.log ? `<textarea id="goals" rows="3">${esc(c.additional_goals ?? '')}</textarea><button class="btn" data-act="goals">Save</button>` : `<div class="ro-text">${esc(c.additional_goals ?? '—')}</div>`}</details>
    <details class="card"><summary>About this contract (text and schedule from the form)</summary>${c.blocks.filter((b) => b.type !== 'case_table').map((b) => b.type === 'text' ? `<p class="lc-text">${esc(b.text)}</p>` : `<table class="simple">${b.rows.map((r) => `<tr>${r.map((x) => `<td>${esc(x)}</td>`).join('')}</tr>`).join('')}</table>`).join('')}</details>`;
        bind();
    };
    const reload = async () => {
        const y = window.scrollY;
        c = await rpc('get_contract', { id });
        draw();
        window.scrollTo(0, y);
    };
    const paintList = () => { const box = ctx.main.querySelector('.lc-rows'); box.innerHTML = listHtml(); bindRows(); };
    async function logRows(keys, extra = {}) {
        const out = await rpc('log_contract_entries', { contract_id: id, row_keys: keys, ...extra });
        await reload();
        const label = keys.length === 1 ? rows.find((r) => r.key === keys[0])?.label ?? '' : `${out.logged} rows`;
        const msg = out.logged ? `Logged ${out.encounter_ref ? out.encounter_ref + ' ' : ''}to ${keys.length === 1 ? '“' + label + '”' : label}${out.skipped ? ` (${out.skipped} already had it)` : ''}`
            : 'Already logged there — nothing added.';
        toast(msg, 'ok', out.ids?.length ? { label: 'Undo', run: async () => {
                try {
                    for (const eid of out.ids)
                        await rpc('remove_contract_entry', { id: eid });
                    toast('Undone.');
                    await reload();
                }
                catch (x) {
                    toast(x.message, 'error');
                }
            } } : undefined);
    }
    function detailSheet(key) {
        const r = rows.find((x) => x.key === key);
        const s = c.rows[key];
        const entries = (s?.entries ?? []);
        sheet(`${r.no}. ${r.label}`, `<p class="muted">Recommended minimum: <b>${esc(r.raw_min || '—')}</b>${r.group ? ' · ' + esc(r.group) : ''}</p>
      ${entries.length ? `<ul class="rows">${entries.map((e) => `<li class="row"><div class="row-main"><div class="row-title">${e.mark === 'encountered' ? esc(e.encounter_ref) : e.mark === 'read_only' ? 'Read only (X)' : 'No idea (⊗)'}</div>
        <div class="row-meta">${e.encounter_date ? fmtDate(e.encounter_date) + ' · ' : ''}${e.mark !== 'encountered' ? 'not counted' : e.certified ? '✓ certified by ' + esc(e.certified_by) : 'not certified yet'}</div></div>
        <div class="row-action">${c.can.certify && e.mark === 'encountered' && !e.certified ? `<button class="btn" data-cert1="${esc(e.id)}">Certify</button>` : ''}${isResident && !e.certified ? `<button class="btn btn-ghost" data-rm="${esc(e.id)}">Remove</button>` : ''}</div></li>`).join('')}</ul>` : empty('Nothing logged on this row yet.')}
      ${c.can.log ? `<form id="one" class="card"><h3>Log on this row</h3>
        <div class="choice-row">${[['encountered', '(#) Encountered'], ['read_only', '(X) Read only'], ['no_idea', '(⊗) No idea']].map(([v, l], i) => `<label class="pill pill-wide"><input type="radio" name="mark" value="${v}" ${i === 0 ? 'checked' : ''}><span>${l}</span></label>`).join('')}</div>
        <div class="two-fields"><label class="field"><span class="label">Case code</span><input name="ref" maxlength="40" pattern="[A-Za-z0-9][A-Za-z0-9._-]{1,39}" placeholder="${esc(c.next_code)} (auto)"></label>
        <label class="field"><span class="label">Date</span><input type="date" name="date" value="${todayManila()}" max="${todayManila()}"></label></div>
        <p class="hint privacy">${esc(ID_WARNING)} Leave the code blank to get the next one automatically; reuse a code to count the same patient on another row.</p>
        <button class="btn btn-primary btn-block">Save</button></form>` : ''}`, (root, close) => {
            root.querySelector('#one')?.addEventListener('submit', async (e) => {
                e.preventDefault();
                const f = new FormData(e.target);
                try {
                    close();
                    await logRows([key], { mark: f.get('mark'), encounter_ref: f.get('ref') || null, encounter_date: f.get('date') || null });
                }
                catch (x) {
                    toast(x.message, 'error');
                }
            });
            root.querySelectorAll('[data-rm]').forEach((b) => b.addEventListener('click', async () => {
                try {
                    await rpc('remove_contract_entry', { id: b.dataset.rm });
                    close();
                    toast('Removed.');
                    await reload();
                }
                catch (x) {
                    toast(x.message, 'error');
                }
            }));
            root.querySelectorAll('[data-cert1]').forEach((b) => b.addEventListener('click', async () => {
                try {
                    await rpc('certify_contract_entries', { contract_id: id, entry_ids: [b.dataset.cert1] });
                    close();
                    toast('Certified.');
                    await reload();
                }
                catch (x) {
                    toast(x.message, 'error');
                }
            }));
        });
    }
    function logCaseSheet() {
        const chosen = new Set();
        sheet('Log a case', `<form id="lc">
      <div class="two-fields"><label class="field"><span class="label">Case code</span><input name="ref" maxlength="40" pattern="[A-Za-z0-9][A-Za-z0-9._-]{1,39}" placeholder="${esc(c.next_code)} (auto)"></label>
      <label class="field"><span class="label">Date seen</span><input type="date" name="date" value="${todayManila()}" max="${todayManila()}"></label></div>
      <p class="hint privacy">${esc(ID_WARNING)}</p>
      <label class="field"><span class="label">Rows this case counts for — tick all that apply</span><input type="search" class="lc-search" id="lcq" placeholder="Search (e.g. sepsis, AKI)"></label>
      <div class="lc-chosen" aria-live="polite"></div>
      <ul class="lc-pick"></ul>
      <div class="sticky-actions"><button class="btn btn-primary" id="lcsave" disabled>Log case</button></div></form>`, (root, close) => {
            const list = root.querySelector('.lc-pick');
            const q = root.querySelector('#lcq');
            const chosenBox = root.querySelector('.lc-chosen');
            const save = root.querySelector('#lcsave');
            const paint = () => {
                const hits = rows.filter((r) => !q.value.trim() || matches(r, q.value)).slice(0, 60);
                list.innerHTML = hits.map((r) => `<li><label class="check"><input type="checkbox" value="${esc(r.key)}" ${chosen.has(r.key) ? 'checked' : ''}>
          <span>${esc(r.no)}. ${esc(r.label)} <small class="muted">${c.rows[r.key]?.reported ?? 0}/${minOf(r) ?? '—'}</small></span></label></li>`).join('') || `<li class="muted">No rows match.</li>`;
                chosenBox.innerHTML = chosen.size ? `${chosen.size} row${chosen.size > 1 ? 's' : ''}: ${[...chosen].map((k) => `<span class="role-chip">${esc(rows.find((r) => r.key === k)?.label ?? k)}</span>`).join(' ')}` : '';
                save.disabled = chosen.size === 0;
                save.textContent = chosen.size > 1 ? `Log case on ${chosen.size} rows` : 'Log case';
            };
            list.addEventListener('change', (e) => { const i = e.target; if (i.checked)
                chosen.add(i.value);
            else
                chosen.delete(i.value); paint(); });
            q.addEventListener('input', paint);
            paint();
            root.querySelector('#lc').addEventListener('submit', async (e) => {
                e.preventDefault();
                const f = new FormData(e.target);
                try {
                    close();
                    await logRows([...chosen], { encounter_ref: f.get('ref') || null, encounter_date: f.get('date') || null });
                }
                catch (x) {
                    toast(x.message, 'error');
                }
            });
        });
    }
    function bindRows() {
        ctx.main.querySelectorAll('[data-plus]').forEach((b) => b.addEventListener('click', async () => {
            b.setAttribute('disabled', '');
            try {
                await logRows([b.dataset.plus]);
            }
            catch (x) {
                toast(x.message, 'error');
                b.removeAttribute('disabled');
            }
        }));
        ctx.main.querySelectorAll('[data-detail]').forEach((b) => b.addEventListener('click', () => detailSheet(b.dataset.detail)));
    }
    function bind() {
        bindRows();
        const search = ctx.main.querySelector('.lc-search');
        let t;
        search.addEventListener('input', () => { window.clearTimeout(t); t = window.setTimeout(() => { st.q = search.value; saveSt(); paintList(); }, 150); });
        ctx.main.querySelectorAll('[data-f]').forEach((b) => b.addEventListener('click', () => {
            st.f = b.dataset.f;
            st.q = search.value;
            saveSt();
            ctx.main.querySelectorAll('[data-f]').forEach((x) => x.classList.toggle('active', x === b));
            paintList();
        }));
        ctx.main.querySelector('[data-act="logcase"]')?.addEventListener('click', logCaseSheet);
        ctx.main.querySelector('[data-act="certall"]')?.addEventListener('click', async () => {
            if (!confirm(`Certify all ${pending()} logged cases for ${c.resident}? Certify only cases you can confirm.`))
                return;
            try {
                const out = await rpc('certify_contract_entries', { contract_id: id, all: true });
                toast(`${out.certified} certified.`);
                await reload();
            }
            catch (x) {
                toast(x.message, 'error');
            }
        });
        ctx.main.querySelector('[data-act="goals"]')?.addEventListener('click', async () => {
            try {
                await rpc('update_contract_goals', { contract_id: id, additional_goals: ctx.main.querySelector('#goals').value });
                toast('Saved.');
            }
            catch (x) {
                toast(x.message, 'error');
            }
        });
        ctx.main.querySelectorAll('[data-sign]').forEach((b) => b.addEventListener('click', async () => {
            const [stage, slot] = b.dataset.sign.split('|');
            if (!confirm(`Sign the ${stage} discussion of this learning contract as ${b.textContent?.replace('Sign as ', '')}?`))
                return;
            try {
                await rpc('sign_contract', { contract_id: id, stage, slot: Number(slot) });
                toast('Signed.');
                await reload();
            }
            catch (x) {
                toast(x.message, 'error');
            }
        }));
    }
    draw();
    if (ctx.params.get('log') === '1' && c.can.log) {
        history.replaceState(null, '', `#/contract/${id}`);
        logCaseSheet();
    }
    ctx.live(reload);
}
// ---------------------------------------------------------------- DOPS record
export async function dopsScreen(ctx) {
    const rid = ctx.params.get('resident') ?? undefined;
    const h = await rpc('dops_history', rid ? { resident_id: rid } : {});
    ctx.main.innerHTML = `<h2 class="section-title">DOPS record</h2>
    <p class="hint">Summative assessment needs the four teaching steps first. Only one qualifying summative (every step 7 or better under the proposed rule; mandatory skills without assist) is credited per skill. All attempts are kept.</p>
    ${['mandatory', 'desirable'].map((cat) => `<h3 class="section-title">${cat === 'mandatory' ? 'Mandatory skills' : 'Desirable skills'}</h3><ul class="rows">${h.filter((s) => s.category === cat).map((s) => {
        const q = s.attempts.find((a) => a.credited);
        return `<li class="row"><div class="row-main"><div class="row-title">${esc(s.name)} ${q ? badge('Qualifying summative recorded', 'ok') : ''}</div>
        <div class="row-meta">Teaching steps: ${[1, 2, 3, 4].map((n) => s.teaching_steps.some((t) => t.step === n) ? `✓${n}` : `○${n}`).join(' ')} · attempts: ${s.attempts.length}</div>
        ${s.attempts.map((a) => `<div class="row-meta"><a href="#/item/${esc(a.id)}">${esc(a.request_code)}</a> · ${esc(a.type ?? '—')} · ${a.step_missed ? badge('Step missed — repeat', 'bad') : a.lowest_step != null ? 'lowest step ' + a.lowest_step : esc(a.status)}${a.assistance ? ' · ' + esc(String(a.assistance).replace('_', ' ')) : ''}${a.credited ? ' · credited' : ''}</div>`).join('')}</div></li>`;
    }).join('')}</ul>`).join('')}`;
}
// ---------------------------------------------------------------- MSF: respondent
export async function surveyScreen(ctx) {
    const list = await rpc('my_surveys');
    const pick = ctx.params.get('i');
    const sv = list.find((s) => s.invitation_id === pick) ?? (list.length === 1 ? list[0] : null);
    if (!sv) {
        ctx.main.innerHTML = `<h2 class="section-title">Feedback surveys</h2>${list.length ? `<ul class="rows">${list.map((s) => `<li class="row"><div class="row-main"><div class="row-title">${esc(s.definition.title)}</div>
      <div class="row-meta">About ${esc(s.subject)} · ${esc(s.period_label)} · closes ${fmtDate(s.closes_on)}</div></div><div class="row-action"><a class="btn btn-primary" href="#/survey?i=${esc(s.invitation_id)}">Answer</a></div></li>`).join('')}</ul>` : empty('No surveys are waiting for you.')}`;
        return;
    }
    const def = sv.definition;
    ctx.main.innerHTML = `<a class="back" href="#/survey">← Surveys</a><section class="card"><h2>${esc(def.title)}</h2><p class="muted">About <b>${esc(sv.subject)}</b> · ${esc(sv.period_label)}</p>
    ${def.instructions.map((i) => `<p class="hint">${esc(i)}</p>`).join('')}
    <p class="hint">Your answers are confidential: the person you describe sees only a summary of at least ${''}several respondents, released by an independent reviewer. This system records that you answered (to prevent duplicates), so answers are not anonymous.</p></section>
    <form id="msf">${renderForm({ ...def, fields: [], narrative: [] }, {}, { editable: true }).replace(/<section class="card app-field">[\s\S]*?<\/section>/, '').replace(/<p class="hint privacy">[\s\S]*?<\/p>/, '')}
    <section class="card">${def.narrative.map((n) => `<label class="field"><span class="label">${esc(n.label)}</span><textarea name="n:${esc(n.key)}" rows="3" maxlength="2000"></textarea></label>`).join('')}
    <label class="field"><span class="label">Profession/Position${sv.template_code === 'F08-MSF-RES' ? ' <span class="req">required</span>' : ''}</span><input name="profession"></label>
    <p class="hint privacy">${esc(ID_WARNING)} Avoid details that identify you or others.</p>
    <div class="sticky-actions"><button class="btn btn-primary">Submit answers</button></div></section></form>`;
    const form = ctx.main.querySelector('#msf');
    form.addEventListener('submit', async (e) => {
        e.preventDefault();
        const r = collect(form, {});
        const narrative = {};
        form.querySelectorAll('textarea[name^="n:"]').forEach((t) => { if (t.value.trim())
            narrative[t.name.slice(2)] = t.value; });
        Object.entries(r.text ?? {}).forEach(([k, v]) => { if (k.endsWith('.feedback'))
            narrative[k] = v; });
        try {
            await rpc('submit_msf', { invitation_id: sv.invitation_id, answers: r.scores ?? {}, narrative, profession_position: form.querySelector('[name=profession]').value });
            toast('Thank you — answers submitted.');
            ctx.go('#/survey');
        }
        catch (x) {
            toast(x.message, 'error');
        }
    });
}
// ---------------------------------------------------------------- MSF: report (reviewer / subject / officer)
export async function msfScreen(ctx, id) {
    const mine = await rpc('my_msf');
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
    ${items.length ? `<section class="card"><h3>Items</h3><table class="simple"><thead><tr><th>Item</th><th>Mean</th><th>Answered</th><th>N/A</th><th>No answer</th></tr></thead><tbody>${items.map((i) => `<tr><td>${esc(i.key)}</td><td>${i.mean ?? '—'}</td><td>${i.n_scored}</td><td>${i.n_na}</td><td>${i.n_missing}</td></tr>`).join('')}</tbody></table>
      <p class="hint">Means exclude N/A and unanswered items; those are counted separately, never as zero.</p></section>` : ''}
    ${rep.by_group ? `<section class="card"><h3>By respondent group</h3><ul class="plain">${rep.by_group.map((g) => `<li>${esc(g.group)}: ${g.suppressed ? 'too few to show' : g.n + ' responses'}</li>`).join('')}</ul></section>` : ''}
    ${rep.comments ? `<section class="card"><h3>${rep.view === 'reviewer' ? 'Comments — choose which to share (leave out anything identifying)' : 'Comments released by the reviewer'}</h3>
      <ul class="plain">${rep.comments.map((c) => `<li>${rep.view === 'reviewer' ? `<label><input type="checkbox" data-c="${esc(c.id)}"> ` : ''}<b>${esc(c.field)}</b>: ${esc(c.text)}${rep.view === 'reviewer' ? '</label>' : ''}</li>`).join('') || '<li class="muted">None</li>'}</ul>
      ${rep.view === 'reviewer' && rep.status !== 'released' ? '<button class="btn btn-primary" data-act="release">Release summary</button>' : ''}</section>` : ''}`;
    ctx.main.querySelector('[data-act="release"]')?.addEventListener('click', async () => {
        const ids = Array.from(ctx.main.querySelectorAll('[data-c]:checked')).map((i) => i.dataset.c);
        try {
            await rpc('release_msf', { campaign_id: id, approved_comment_ids: ids });
            toast('Released.');
            await msfScreen(ctx, id);
        }
        catch (x) {
            toast(x.message, 'error');
        }
    });
}
async function newMsf(ctx) {
    const people = await rpc('admin_people');
    const opt = (filter) => people.filter(filter).map((p) => `<option value="${esc(p.id)}">${esc(p.full_name)}</option>`).join('');
    await sheet('Set up MSF', `<form id="nm">
    <label class="field"><span class="label">Form</span><select name="template_code"><option value="F08-MSF-RES">Form 8 — about a resident</option><option value="F18-MSF-FAC">Form 18 — about faculty / Chair / Training Officer</option></select></label>
    <label class="field"><span class="label">About</span><select name="subject_id">${opt((p) => p.id !== ctx.me.person.id)}</select></label>
    <label class="field"><span class="label">Capacity (Form 18)</span><select name="subject_capacity"><option value="training_core">Training Core Faculty</option><option value="chair">Chair</option><option value="training_officer">Training Officer</option></select></label>
    <label class="field"><span class="label">Period</span><input name="period_label" required placeholder="M2 2027"></label>
    <label class="field"><span class="label">Closes on</span><input type="date" name="closes_on" required></label>
    <label class="field"><span class="label">Independent reviewer</span><select name="reviewer_id">${opt(() => true)}</select></label>
    <label class="field"><span class="label">Respondents</span><select name="respondents" multiple size="6">${opt(() => true)}</select></label>
    <button class="btn btn-primary btn-block">Create and invite</button></form>`, (root, close) => {
        root.querySelector('#nm').addEventListener('submit', async (e) => {
            e.preventDefault();
            const f = e.target;
            const d = Object.fromEntries(new FormData(f));
            try {
                const c = await rpc('create_msf_campaign', { template_code: d.template_code, subject_id: d.subject_id, subject_capacity: d.subject_capacity,
                    period_label: d.period_label, closes_on: d.closes_on, reviewer_id: d.reviewer_id });
                const resp = Array.from(f.elements.namedItem('respondents').selectedOptions).map((o) => ({ person_id: o.value, group: 'colleague' }));
                await rpc('invite_msf', { campaign_id: c.id, respondents: resp });
                toast('MSF created and invitations sent.');
                close();
                await msfScreen(ctx, undefined);
            }
            catch (x) {
                toast(x.message, 'error');
            }
        });
    });
}
