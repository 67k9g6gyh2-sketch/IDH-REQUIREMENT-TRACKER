// Consultant / evaluator workspace: queue, "Evaluate now", and the evaluation form with server autosave and signing.
import { rpc, newToken } from './api.js';
import { esc, fmtDate, fmtTime, toast, sheet, empty, statusLabel, badge, outcomeBadge, todayManila } from './dom.js';
import { renderForm, collect, summary, localCompute } from './form.js';
import { todoCard } from './inbox.js';
const ROMAN = ['', 'I', 'II', 'III'];
const TABS = [['pending', 'Pending'], ['upcoming', 'Upcoming'], ['drafts', 'Drafts'], ['awaiting_signature', 'Awaiting release'], ['reviews', 'Reviews'], ['contracts', 'Contracts'], ['completed', 'Completed']];
export async function screen(ctx, tab) {
    if (tab === 'now')
        return evaluateNow(ctx);
    return queue(ctx);
}
function row(r, tab) {
    if (r.kind === 'review' || r.kind === 'contract')
        return `<li class="row"><div class="row-main"><div class="row-title">${esc(r.resident)}</div><div class="row-meta">${esc(r.title)}${r.status ? ' · ' + esc(String(r.status).replace('_', ' ')) : ''}</div></div>
    <div class="row-action"><a class="btn btn-primary" href="#/${r.kind}/${esc(r.id)}">${r.kind === 'review' ? 'Review' : 'Open'}</a></div></li>`;
    const overdue = r.due_on && r.due_on < todayManila();
    const action = tab === 'pending' ? 'Respond' : tab === 'completed' ? 'View' : tab === 'awaiting_signature' ? 'Release' : 'Continue';
    return `<li class="row"><div class="row-main">
      <div class="row-title">${esc(r.resident)} · YL ${ROMAN[r.year_level] ?? '—'} <span class="code">${esc(r.request_code)}</span></div>
      <div class="row-meta">${esc(r.title)}${r.rotation ? ' · ' + esc(r.rotation) : ''}${r.encounter_ref ? ' · case ' + esc(r.encounter_ref) : ''}</div>
      <div class="row-meta">${overdue ? badge('Overdue', 'bad') : r.due_on ? badge('Due ' + fmtDate(r.due_on), 'info') : ''}${r.age_days != null ? ` · waiting ${r.age_days} d` : ''}${r.signed_at ? ' · signed ' + fmtDate(r.signed_at) : ''}</div>
    </div><div class="row-action"><a class="btn ${tab === 'pending' || tab === 'drafts' ? 'btn-primary' : 'btn-ghost'}" href="#/evaluate/${esc(r.id)}">${action}</a></div></li>`;
}
async function queue(ctx) {
    const [q, reviews, contracts, act] = await Promise.all([rpc('evaluator_queue'), rpc('list_submissions', { role: 'reviewer' }), rpc('my_contracts'),
        rpc('my_actions').catch(() => ({ items: [] }))]);
    q.reviews = reviews.map((r) => ({ id: r.id, kind: 'review', resident: r.resident, title: r.title, submitted_at: r.submitted_at }));
    q.contracts = contracts.filter((c) => c.resident !== ctx.me.person.full_name).map((c) => ({ id: c.id, kind: 'contract', resident: c.resident, title: `Learning contract — ${c.area}`, status: c.status }));
    const tab = ctx.params.get('tab') ?? (q.pending.length ? 'pending' : q.drafts.length ? 'drafts' : 'pending');
    ctx.main.innerHTML = `<h2 class="section-title">${ctx.ws === 'officer' ? 'My evaluations' : 'Evaluation queue'}</h2>
    ${todoCard(act.items.filter((x) => !['respond', 'finish', 'release', 'review'].includes(x.kind)), 'Also waiting for you')}
    <div class="segmented" role="tablist">${TABS.map(([k, l]) => `<a role="tab" aria-selected="${k === tab}" class="${k === tab ? 'active' : ''}" href="#/e/queue?tab=${k}">${l} <span class="count">${q[k].length}</span></a>`).join('')}</div>
    ${q[tab].length ? `<ul class="rows">${q[tab].map((r) => row(r, tab)).join('')}</ul>` : empty(tab === 'pending' ? 'No requests are waiting for you.' : 'Nothing here.')}
    <section class="card"><h3>Evaluate now</h3><p class="muted">Start a form for an assigned resident without waiting for a request.</p><a class="btn" href="#/e/now">Choose resident</a></section>`;
}
async function evaluateNow(ctx) {
    const q = await rpc('evaluator_queue');
    const tpls = [['F05-MINICEX', 'Mini-CEX'], ['F06-CBD', 'Case-Based Discussion'], ['F10-OMT', 'One-Minute Teacher'], ['F07-DOPS', 'DOPS'], ['F03-ORAL', 'Oral exam / OSCE'], ['F04-CONF', 'Conference (GR / CMC / M&M)']];
    ctx.main.innerHTML = `<h2 class="section-title">Evaluate now</h2>
    ${q.assigned_residents.length ? `<form class="card" id="now">
      <fieldset class="field"><legend class="label">Resident (assigned to you today)</legend>${q.assigned_residents.map((r, i) => `<label class="radio-card"><input type="radio" name="resident" value="${esc(r.id)}" ${i === 0 ? 'checked' : ''}><span><b>${esc(r.full_name)}</b><small>YL ${ROMAN[r.year_level] ?? '—'}${r.rotation ? ' · ' + esc(r.rotation) : ''}</small></span></label>`).join('')}</fieldset>
      <label class="field"><span class="label">Form</span><select name="template">${tpls.map(([c, l]) => `<option value="${c}">${esc(l)}</option>`).join('')}</select></label>
      <label class="field"><span class="label">Date of encounter</span><input type="date" name="date" value="${todayManila()}" max="${todayManila()}"></label>
      <label class="field"><span class="label">Case code (de-identified)</span><input name="ref" maxlength="40" pattern="[A-Za-z0-9][A-Za-z0-9._-]{1,39}" placeholder="e.g. ICU-2612-03"></label>
      <div class="sticky-actions"><button class="btn btn-primary">Start</button></div></form>`
        : empty('No residents are assigned to you today. The Training Officer manages assignments.')}`;
    const form = ctx.main.querySelector('#now');
    const token = newToken();
    form?.addEventListener('submit', async (e) => {
        e.preventDefault();
        const f = new FormData(form);
        try {
            const out = await rpc('start_evaluation', { resident_id: f.get('resident'), template_code: f.get('template'), encounter_date: f.get('date'),
                encounter_ref: String(f.get('ref') || '') || null, client_token: token });
            ctx.go(`#/evaluate/${out.id}`);
        }
        catch (x) {
            toast(x.message, 'error');
        }
    });
}
// ---------------------------------------------------------------- the evaluation form
const unsavedKey = (id) => `idh-unsaved:${id}`;
export async function evaluate(ctx, id) {
    let a = await rpc('get_assessment', { id });
    const def = a.template.definition;
    if (!a.can.edit && !a.can.respond && !a.can.release) {
        location.hash = `#/item/${id}`;
        return;
    }
    if (a.can.respond) {
        ctx.main.innerHTML = `<a class="back" href="#/e/queue">← Queue</a><section class="card">
      <div class="title-row"><h2>${esc(def.title)}</h2><span class="code">${esc(a.request_code)}</span></div>
      <dl class="prefill"><div><dt>Resident</dt><dd>${esc(a.resident.full_name)} · YL ${ROMAN[a.year_level] ?? '—'}</dd></div>
      <div><dt>Rotation</dt><dd>${esc(a.rotation?.area ?? '—')}</dd></div><div><dt>Encounter</dt><dd>${esc(a.encounter_ref ?? '—')} · ${fmtDate(a.encounter_date)}</dd></div>
      ${a.requirement ? `<div><dt>Requirement</dt><dd>${esc(a.requirement.label)} M${a.requirement.month_no} · due ${fmtDate(a.requirement.due_on)}</dd></div>` : ''}
      ${a.skill_key ? `<div><dt>Procedure</dt><dd>${esc(def.skills?.find((s) => s.key === a.skill_key)?.skill_name ?? a.skill_key)}</dd></div>` : ''}</dl>
      ${a.resident_note ? `<p class="note">Resident’s note: “${esc(a.resident_note)}”</p>` : ''}
      <div class="sticky-actions"><button class="btn btn-ghost" data-act="decline">Decline…</button><button class="btn btn-primary" data-act="accept">Accept and evaluate</button></div></section>`;
        ctx.main.querySelector('[data-act="accept"]').addEventListener('click', async () => {
            try {
                await rpc('respond_request', { id, row_version: a.row_version, decision: 'accept' });
                await evaluate(ctx, id);
            }
            catch (x) {
                toast(x.message, 'error');
            }
        });
        ctx.main.querySelector('[data-act="decline"]').addEventListener('click', () => sheet('Decline request', `<form id="dec">
      <label class="field"><span class="label">Reason (the resident sees this)</span><textarea name="reason" rows="3" required minlength="3"></textarea></label>
      <button class="btn btn-primary btn-block">Decline</button></form>`, (root, close) => {
            root.querySelector('#dec').addEventListener('submit', async (e) => {
                e.preventDefault();
                const reason = String(new FormData(e.target).get('reason') || '');
                try {
                    await rpc('respond_request', { id, row_version: a.row_version, decision: 'decline', reason });
                    close();
                    toast('Declined.');
                    ctx.go('#/e/queue');
                }
                catch (x) {
                    toast(x.message, 'error');
                }
            });
        }));
        return;
    }
    if (a.can.release && !a.can.edit) {
        ctx.main.innerHTML = `<a class="back" href="#/e/queue">← Queue</a><section class="card"><h2>${esc(def.title)} <span class="code">${esc(a.request_code)}</span></h2>
      <p>Signed. Feedback has not been released to the resident yet.</p><button class="btn btn-primary" data-act="release">Release feedback</button></section>`;
        ctx.main.querySelector('[data-act="release"]').addEventListener('click', async () => {
            try {
                await rpc('release_feedback', { id, row_version: a.row_version });
                toast('Released.');
                ctx.go(`#/item/${id}`);
            }
            catch (x) {
                toast(x.message, 'error');
            }
        });
        return;
    }
    // editable: restore anything not yet saved on the server first
    let resp = a.draft?.responses ?? (a.versions.length ? a.versions[a.versions.length - 1].responses : {});
    try {
        const local = JSON.parse(localStorage.getItem(unsavedKey(id)) || 'null');
        if (local && local.row_version === a.row_version) {
            resp = local.responses;
            toast('Restored entries that were not saved yet.');
        }
    }
    catch { /* ignore */ }
    if (!resp.evaluation_type && a.evaluation_type)
        resp.evaluation_type = a.evaluation_type;
    if (!resp.skill && a.skill_key)
        resp.skill = a.skill_key;
    let lastSaved = a.draft?.saved_at;
    let dirty = false, saving = false, timer;
    const draw = () => {
        ctx.main.innerHTML = `<a class="back" href="#/e/queue">← Queue</a>
      <section class="card head-card"><div class="title-row"><h2>${esc(def.title)}</h2><span class="code">${esc(a.request_code)}</span></div>
        <p class="muted">${esc(a.resident.full_name)} · YL ${ROMAN[a.year_level] ?? '—'} · ${esc(a.rotation?.area ?? 'no rotation')} · case ${esc(a.encounter_ref ?? '—')} · ${fmtDate(a.encounter_date)}</p>
        ${a.template.review_status !== 'published' ? `<p class="hint">${badge('Template under review', 'warn')} Wording is from the source PDF; open review flags are listed in Configuration.</p>` : ''}
        ${a.resident_note ? `<p class="note">Resident’s note: “${esc(a.resident_note)}”</p>` : ''}
        ${a.versions.length ? `<p class="hint">${badge('Correction', 'warn')} Reopened for correction. Signing creates version ${a.versions.length + 1}; version ${a.versions.length} stays unchanged.</p>` : ''}
      </section>
      ${def.case_selection && a.proposed_cases?.length ? `<section class="card"><h3>Select one proposed case</h3><div class="choice-row">${a.proposed_cases.map((c) => `<button type="button" class="btn ${a.encounter_ref === c ? 'btn-primary' : ''}" data-case="${esc(c)}">${esc(c)}</button>`).join('')}</div></section>` : ''}
      ${def.skills ? `<section class="card" id="teaching"><h3>Four-step teaching</h3><p class="muted">Loading…</p></section>` : ''}
      <form id="evalform" novalidate>${renderForm(def, resp, { editable: true, skill: a.skill_key, lockSkill: !!a.skill_key && a.started_by === 'resident' })}</form>
      <div class="savebar" role="status" aria-live="polite">
        <span class="save-state"></span>
        <span class="savebar-actions">${a.started_by === 'evaluator' && !a.versions.length && ['draft', 'in_progress'].includes(a.status) ? '<button class="btn btn-ghost" data-act="discard">Discard draft</button>' : ''}${a.can.return ? '<button class="btn btn-ghost" data-act="return">Return to resident…</button>' : ''}
        <button class="btn btn-primary" data-act="review">Review and sign</button></span>
      </div>`;
        const form = ctx.main.querySelector('#evalform');
        form.addEventListener('input', onChange);
        form.addEventListener('change', (e) => { if (e.target.dataset.act === 'skill-change') {
            resp = collect(form, resp);
            draw();
        } onChange(); });
        form.addEventListener('click', (e) => {
            const b = e.target.closest('[data-act="clear-score"]');
            if (b) {
                form.querySelectorAll(`input[name="s:${CSS.escape(b.dataset.key)}"]`).forEach((i) => (i.checked = false));
                onChange();
            }
        });
        ctx.main.querySelector('[data-act="review"]').addEventListener('click', review);
        ctx.main.querySelector('[data-act="return"]')?.addEventListener('click', returnSheet);
        ctx.main.querySelector('[data-act="discard"]')?.addEventListener('click', async () => {
            if (!confirm('Discard this unsigned evaluation? Nothing is sent to the resident.'))
                return;
            try {
                await rpc('discard_draft', { id });
                localStorage.removeItem(unsavedKey(id));
                toast('Draft discarded.');
                ctx.go('#/e/queue');
            }
            catch (x) {
                toast(x.message, 'error');
            }
        });
        ctx.main.querySelectorAll('[data-case]').forEach((b) => b.addEventListener('click', async () => {
            await save();
            try {
                const out = await rpc('select_case', { id, row_version: a.row_version, case: b.dataset.case });
                a.row_version = out.row_version;
                a.encounter_ref = b.dataset.case;
                draw();
            }
            catch (x) {
                toast(x.message, 'error');
            }
        }));
        if (def.skills)
            teaching();
        showState();
    };
    const showState = (msg, bad = false) => {
        const el = ctx.main.querySelector('.save-state');
        if (el) {
            el.textContent = msg ?? (dirty ? 'Unsaved changes' : lastSaved ? `Saved ${fmtTime(lastSaved)}` : 'Not saved yet');
            el.classList.toggle('bad', bad);
        }
    };
    const updateScores = () => {
        const comp = localCompute(def, resp);
        ctx.main.querySelectorAll('.section-score').forEach((el) => {
            const c = comp[el.dataset.sec];
            const b = el.querySelector('b');
            if (b && c)
                b.textContent = c.complete ? c.score.toFixed(2) : `Incomplete (${c.scored}/${c.required} scored)`;
        });
    };
    function onChange() {
        const form = ctx.main.querySelector('#evalform');
        resp = collect(form, resp);
        dirty = true;
        updateScores();
        showState();
        try {
            localStorage.setItem(unsavedKey(id), JSON.stringify({ row_version: a.row_version, responses: resp }));
        }
        catch { /* quota */ }
        window.clearTimeout(timer);
        timer = window.setTimeout(save, 1500);
    }
    async function save() {
        if (saving) {
            window.clearTimeout(timer);
            timer = window.setTimeout(save, 800);
            return false;
        }
        if (!dirty)
            return true;
        saving = true;
        showState('Saving…');
        const sent = JSON.stringify(resp);
        try {
            const out = await rpc('save_draft', { id, row_version: a.row_version, responses: resp });
            a.row_version = out.row_version;
            lastSaved = out.saved_at;
            dirty = JSON.stringify(resp) !== sent;
            if (!dirty)
                localStorage.removeItem(unsavedKey(id));
            showState();
            return true;
        }
        catch (x) {
            const e = x;
            showState(e.conflict ? 'Changed elsewhere — reload to continue (your entries are kept on this device)' : `Not saved: ${e.message}`, true);
            if (!e.conflict) {
                window.clearTimeout(timer);
                timer = window.setTimeout(save, 10000);
            }
            return false;
        }
        finally {
            saving = false;
        }
    }
    async function review() {
        if (!(await save()) && dirty) {
            toast('Save failed — check your connection before signing.', 'error');
            return;
        }
        const comp = localCompute(def, resp);
        const incomplete = Object.entries(comp).filter(([, c]) => !c.complete).map(([k]) => (def.sections.find((s) => s.key === k)?.title) || k);
        // the same checks the server makes when signing, shown before signing with a way to jump to each field
        const problems = [];
        if ((def.header_fields ?? []).some((f) => f.key === 'evaluation_type') && !resp.evaluation_type)
            problems.push(['Choose Formative or Summative', '[name="evaluation_type"], [name="h:evaluation_type"]']);
        if (def.case_selection && a.proposed_cases?.length && !a.encounter_ref)
            problems.push(['Select one of the proposed cases', '[data-case]']);
        for (const sec of def.sections ?? []) {
            if (comp[sec.key]?.complete && (sec.fields ?? []).some((f) => f.key === 'feedback') && !String(resp.text?.[`${sec.key}.feedback`] ?? '').trim())
                problems.push([`Write feedback for “${sec.title}”`, `[name="t:${sec.key}.feedback"]`]);
        }
        if (!Object.values(comp).some((c) => c.complete) && !def.skills)
            problems.push(['Score at least one complete section', '#evalform']);
        if (problems.length) {
            await sheet('Before you sign', `<p>Please complete:</p><ul class="rows">${problems.map(([t, sel], i) => `<li class="row"><div class="row-main"><div class="row-title">${esc(t)}</div></div>
        <div class="row-action"><button class="btn" data-goto="${i}">Go to it</button></div></li>`).join('')}</ul>`, (root, close) => {
                root.querySelectorAll('[data-goto]').forEach((b) => b.addEventListener('click', () => {
                    close();
                    const el = ctx.main.querySelector(problems[Number(b.dataset.goto)][1]);
                    el?.scrollIntoView({ behavior: 'smooth', block: 'center' });
                    window.setTimeout(() => el?.focus?.(), 400);
                }));
            });
            return;
        }
        await sheet('Review and sign', `${summary(def, resp)}
      ${incomplete.length ? `<p class="hint">${badge('Incomplete', 'warn')} ${esc(incomplete.join(', '))} will be recorded as incomplete — no score is shown for them.</p>` : ''}
      ${resp.next_step ? `<p><b>Agreed next step:</b> ${esc(resp.next_step)}</p>` : ''}
      <label class="check"><input type="checkbox" id="attest"> <span>I personally observed or assessed this resident and this record is accurate. I am signing as <b>${esc(ctx.me.person.full_name)}</b>.</span></label>
      <p class="form-error" role="alert" hidden></p>
      <button class="btn btn-primary btn-block" id="signbtn">Sign</button>`, (root, close) => {
            const err = root.querySelector('.form-error');
            root.querySelector('#signbtn').addEventListener('click', async (e) => {
                if (!root.querySelector('#attest').checked) {
                    err.textContent = 'Tick the attestation to sign.';
                    err.hidden = false;
                    return;
                }
                e.currentTarget.disabled = true;
                try {
                    const out = await rpc('sign_assessment', { id, row_version: a.row_version, attest: true, responses: resp });
                    localStorage.removeItem(unsavedKey(id));
                    close();
                    toast(out.status === 'released' ? 'Signed and released to the resident.' : 'Signed.');
                    await afterSign(out);
                }
                catch (x) {
                    err.textContent = x.message;
                    err.hidden = false;
                    e.currentTarget.disabled = false;
                }
            });
        });
    }
    async function afterSign(out) {
        const q = await rpc('evaluator_queue');
        const next = q.pending[0] ?? q.drafts[0] ?? q.upcoming[0];
        ctx.main.innerHTML = `<section class="card done-card"><h2>Signed — version ${out.version}</h2>${outcomeBadge(out.computed?.outcome)}
      ${summary(def, resp, out.computed)}
      <div class="actions">${next ? `<a class="btn btn-primary" href="#/evaluate/${esc(next.id)}">Next: ${esc(next.resident)} — ${esc(next.title)}</a>` : '<p>No other evaluations are waiting.</p>'}
      <a class="btn btn-ghost" href="#/item/${esc(id)}">View signed record</a><a class="btn btn-ghost" href="#/e/queue">Queue</a></div></section>`;
    }
    async function teaching() {
        const box = ctx.main.querySelector('#teaching');
        const skill = resp.skill ?? a.skill_key;
        if (!box)
            return;
        if (!skill) {
            box.innerHTML = '<h3>Four-step teaching</h3><p class="muted">Choose the procedure first.</p>';
            return;
        }
        const hist = await rpc('dops_history', { resident_id: a.resident.id });
        const s = hist.find((x) => x.skill === skill);
        const done = new Set((s?.teaching_steps ?? []).map((t) => t.step));
        box.innerHTML = `<h3>Four-step teaching — ${esc(s?.name ?? skill)}</h3><p class="hint">Required before a summative assessment (Form 7, III).</p>
      <ol class="plain">${def.teaching_steps.map((t) => `<li>${esc(t.text)} ${done.has(Number(t.key)) ? badge('Done', 'ok') : `<button type="button" class="btn btn-ghost" data-step="${t.key}">Record as done today</button>`}</li>`).join('')}</ol>`;
        box.querySelectorAll('[data-step]').forEach((b) => b.addEventListener('click', async () => {
            try {
                await rpc('record_dops_teaching', { resident_id: a.resident.id, skill_key: skill, step: Number(b.dataset.step) });
                await teaching();
            }
            catch (x) {
                toast(x.message, 'error');
            }
        }));
    }
    function returnSheet() {
        sheet('Return to resident', `<form id="ret"><p class="hint">Use this when the resident’s part (case code, date, note) needs correcting. Your scores stay private.</p>
      <label class="field"><span class="label">What needs correcting?</span><textarea name="reason" rows="3" required></textarea></label><button class="btn btn-primary btn-block">Return</button></form>`, (root, close) => {
            root.querySelector('#ret').addEventListener('submit', async (e) => {
                e.preventDefault();
                await save();
                try {
                    await rpc('return_to_resident', { id, row_version: a.row_version, reason: new FormData(e.target).get('reason') });
                    close();
                    toast('Returned to the resident.');
                    ctx.go('#/e/queue');
                }
                catch (x) {
                    toast(x.message, 'error');
                }
            });
        });
    }
    window.addEventListener('beforeunload', (e) => { if (dirty) {
        e.preventDefault();
    } }, { once: true });
    draw();
    void statusLabel;
}
