// Training Officer (department) and Training Core (assigned residents): requirement grid with drill-down,
// workload, unassigned requests, delays, configuration review and exports.
import { rpc } from './api.js';
import { esc, fmtDate, fmtDateTime, fmtTime, todayManila, toast, sheet, empty, statusLabel, badge, outcomeBadge } from './dom.js';
import { liveState, onLiveState } from './live.js';
const ROMAN = ['', 'I', 'II', 'III'];
export async function screen(ctx, tab) {
    if (tab === 'dept')
        return grid(ctx, 'department');
    if (tab === 'config')
        return config(ctx);
    if (tab === 'reports')
        return reports(ctx);
}
export async function mentees(ctx) { return grid(ctx, 'mentees'); }
function cellHtml(c) {
    if (!c)
        return '<span class="muted">—</span>';
    // "so far" = windows opened by today (this month included) plus anything done ahead of time. Older API: due to date.
    const soFar = c.so_far ?? c.due, doneSoFar = c.done_so_far ?? c.done_due;
    const tone = c.overdue ? 'bad' : c.this_month_open ? 'pending' : soFar > 0 && doneSoFar >= soFar ? 'ok' : 'neutral';
    const tip = `${doneSoFar} of ${soFar} required so far are complete (this month counts once it opens) · ${c.done} of ${c.year} for the year`
        + `${c.overdue ? ` · ${c.overdue} overdue` : ''}${c.this_month_open ? ' · due this month' : ''}${c.exempt ? ` · ${c.exempt} exempt` : ''}`;
    return `<span class="cell cell-${tone}" title="${esc(tip)}"><b>${doneSoFar}/${soFar}</b><small>so far</small><small>${c.done}/${c.year} year</small>`
        + `${c.overdue ? `<em>${c.overdue} late</em>` : c.this_month_open ? '<em class="due">due this month</em>' : ''}</span>`;
}
const VERB = {
    requested: 'requested', accepted: 'accepted', declined: 'declined', started: 'started', returned: 'returned',
    resubmitted: 'resubmitted', signed: 'signed', released: 'released feedback on', acknowledged: 'acknowledged',
    reopened: 'reopened', reassigned: 'reassigned', cancelled: 'cancelled', expired: 'let expire', submitted: 'submitted',
    reviewed: 'reviewed', certified: 'certified entries in', exam_entered: 'entered a result for',
};
function ago(at, now = Date.now()) {
    const s = Math.max(0, Math.round((now - new Date(at).getTime()) / 1000));
    if (s < 45)
        return 'just now';
    if (s < 3600)
        return `${Math.round(s / 60)} min ago`;
    if (s < 86400)
        return `${Math.round(s / 3600)} h ago`;
    return fmtDateTime(at);
}
function activityHtml(list, seen) {
    if (!list.length)
        return '<p class="muted">No activity in the last 30 days.</p>';
    return `<ul class="activity">${list.map((x) => {
        const key = `${x.at}|${x.kind}|${x.action}|${x.request_code ?? x.title}`;
        const fresh = seen.size > 0 && !seen.has(key);
        const actor = x.actor ?? 'System';
        const what = `${esc(x.title)}${x.request_code ? ` <span class="code">${esc(x.request_code)}</span>` : ''}`;
        const whom = x.resident && x.resident !== x.actor ? ` · <span class="muted">${esc(x.resident)}</span>` : '';
        const body = `<b>${esc(actor)}</b> ${esc(VERB[x.action] ?? x.action)} ${what}${whom}`;
        return `<li class="${fresh ? 'fresh' : ''}" data-key="${esc(key)}"><time datetime="${esc(x.at)}" title="${esc(fmtDateTime(x.at))}">${esc(ago(x.at))}</time>
      <span>${x.link ? `<a href="${esc(x.link)}">${body}</a>` : body}</span></li>`;
    }).join('')}</ul>`;
}
function liveText(st) {
    if (st === 'live')
        return ['live', 'Live'];
    if (st === 'connecting')
        return ['connecting', 'Connecting…'];
    if (st === 'offline')
        return ['offline', 'Offline — last update shown'];
    return ['polling', 'Auto-refresh every 30 s'];
}
async function grid(ctx, scope) {
    const p = ctx.params;
    const filters = {};
    for (const k of ['year_level', 'month_no', 'area_code', 'evaluator_id']) {
        const v = p.get(k);
        if (v)
            filters[k] = v;
    }
    const onlyOverdue = p.get('status') === 'overdue';
    const [g0, ref, act0] = await Promise.all([rpc('officer_grid', filters), rpc('reference_data'),
        rpc('officer_activity', { limit: 20 }).catch(() => null)]);
    const LBL = { year_level: 'Year level', month_no: 'Training month', area_code: 'Rotation', evaluator_id: 'Evaluator', status: 'Status' };
    const sel = (name, opts) => `<label class="field inline"><span class="label">${LBL[name]}</span><select name="${name}"><option value="">All</option>${opts.map(([v, l]) => `<option value="${esc(v)}" ${p.get(name) === v ? 'selected' : ''}>${esc(l)}</option>`).join('')}</select></label>`;
    const month = g0.training_month ? ` · M${g0.training_month}` : '';
    const active = ['year_level', 'month_no', 'area_code', 'evaluator_id', 'status'].filter((k) => p.get(k)).length;
    ctx.main.innerHTML = `<div class="title-line"><h2 class="section-title">${scope === 'mentees' ? 'My residents' : 'Department'} <small class="muted">${esc(g0.academic_year?.label ?? '')}${month}</small></h2>
      <p class="live-line" aria-live="polite"><span class="live-pill" data-live-pill></span> <span class="muted" data-updated></span></p></div>
    <div class="kpi-row" data-kpis></div>
    <details class="filter-panel" ${active || window.innerWidth >= 900 ? 'open' : ''}><summary>Filters${active ? ` <span class="badge badge-info">${active} active</span>` : ''}</summary>
    <form class="filters" id="filters">
      ${sel('year_level', [['1', 'YL I'], ['2', 'YL II'], ['3', 'YL III']])}
      ${sel('month_no', Array.from({ length: 12 }, (_, i) => [String(i + 1), `M${i + 1}`]))}
      ${sel('area_code', ref.areas.map((a) => [a.code, a.name]))}
      ${scope === 'department' ? sel('evaluator_id', g0.workload.map((w) => [w.evaluator_id, w.evaluator])) : ''}
      ${sel('status', [['overdue', 'Has overdue items']])}
    </form></details>
    ${act0 ? `<section class="card activity-card"><div class="title-row"><h3>Recent activity</h3><button class="link" data-more hidden>Show more</button></div><div data-activity></div></section>` : ''}
    <p class="hint">Cells: <b>done / required so far</b> (a month counts once it opens) · done / year.
      <span class="legend"><span class="cell-bad">late</span> <span class="cell-pending">due this month</span> <span class="cell-ok">✓ up to date</span></span>
      No ranking. Draft rules await departmental confirmation.<span data-unresolved></span></p>
    <section class="grid-wrap" data-grid></section>
    <div data-dept></div>`;
    const pill = ctx.main.querySelector('[data-live-pill]');
    const showState = (st) => { const [cls, txt] = liveText(st); pill.className = `live-pill ${cls}`; pill.textContent = txt; };
    showState(liveState());
    const off = onLiveState((st) => { if (!document.body.contains(pill)) {
        off();
        return;
    } showState(st); });
    let prevCells = new Map();
    let seen = new Set();
    let lastAct = act0 ?? [];
    let updatedAt = Date.now();
    let showAll = false;
    const paintActivity = () => {
        const box = ctx.main.querySelector('[data-activity]');
        if (box)
            box.innerHTML = activityHtml(showAll ? lastAct : lastAct.slice(0, 4), seen);
        const more = ctx.main.querySelector('[data-more]');
        if (more) {
            more.hidden = lastAct.length <= 4;
            more.textContent = showAll ? 'Show less' : `Show all ${lastAct.length}`;
        }
    };
    ctx.main.querySelector('[data-more]')?.addEventListener('click', () => { showAll = !showAll; paintActivity(); });
    const paint = (g, act) => {
        const residents = onlyOverdue ? g.residents.filter((r) => Object.values(r.cells).some((c) => c.overdue)) : g.residents;
        const needSupport = g.residents.filter((r) => r.below_mpl > 0 || Object.values(r.cells).reduce((n, c) => n + c.overdue, 0) >= 3);
        const un = ctx.main.querySelector('[data-unresolved]');
        un.innerHTML = (g.unresolved_rules ?? []).length ? ` Not tracked until the department sets the rule: ${g.unresolved_rules.map((r) => esc(r.label)).join(', ')}.` : '';
        const cells = residents.flatMap((r) => Object.values(r.cells));
        const late = cells.reduce((n, c) => n + (c.overdue ?? 0), 0);
        const dueNow = cells.reduce((n, c) => n + (c.this_month_open ?? 0), 0);
        const upToDate = residents.filter((r) => Object.values(r.cells).every((c) => !c.overdue)).length;
        const waiting = (g.workload ?? []).reduce((n, w) => n + w.pending + w.in_progress, 0);
        ctx.main.querySelector('[data-kpis]').innerHTML = `
      <div class="kpi ${late ? 'bad' : 'ok'}"><b>${late}</b><span>late items</span></div>
      <div class="kpi ${dueNow ? 'warn' : ''}"><b>${dueNow}</b><span>due this month</span></div>
      <div class="kpi"><b>${upToDate}/${residents.length}</b><span>residents with nothing late</span></div>
      ${scope === 'department' ? `<div class="kpi"><b>${waiting}</b><span>with evaluators</span></div>` : ''}`;
        const cellBtn = (r, rule, cls, inner) => {
            const key = `${r.id}|${rule.code}`;
            const sig = JSON.stringify(r.cells[rule.code] ?? null);
            const changed = prevCells.size > 0 && prevCells.get(key) !== sig;
            return `<button class="${cls}${changed ? ' flash' : ''}" data-cell="${esc(key)}" aria-label="${esc(r.name)} ${esc(rule.label)}">${inner}</button>`;
        };
        const sub = (r) => `YL ${ROMAN[r.year_level] ?? '—'}${r.rotation ? ' · ' + esc(r.rotation) : ''}${r.below_mpl ? ' · ' + r.below_mpl + ' below MPL' : ''}`;
        ctx.main.querySelector('[data-grid]').innerHTML = `
      <table class="grid"><thead><tr><th scope="col">Resident</th>${g.rules.map((r) => `<th scope="col">${esc(r.label)}${r.status !== 'confirmed' ? '<sup title="draft rule">*</sup>' : ''}</th>`).join('')}</tr></thead>
      <tbody>${residents.map((r) => `<tr><th scope="row"><a href="#/o/resident?id=${esc(r.id)}" data-resident="${esc(r.id)}">${esc(r.name)}</a><small>${sub(r)}</small>${r.last_activity_at ? `<small class="muted">active ${esc(ago(r.last_activity_at))}</small>` : ''}</th>
        ${g.rules.map((rule) => `<td>${cellBtn(r, rule, 'cell-btn', cellHtml(r.cells[rule.code]))}</td>`).join('')}</tr>`).join('')}</tbody></table>
      <ul class="grid-cards">${residents.map((r) => `<li class="card"><div class="title-row"><a href="#/o/resident?id=${esc(r.id)}" data-resident="${esc(r.id)}"><b>${esc(r.name)}</b></a><span class="muted">${sub(r)}</span></div>
        ${r.last_activity_at ? `<p class="muted small">Last activity ${esc(ago(r.last_activity_at))}</p>` : ''}
        <div class="chips">${g.rules.map((rule) => cellBtn(r, rule, 'chip-btn', `<span>${esc(rule.label)}</span>${cellHtml(r.cells[rule.code])}`)).join('')}</div></li>`).join('')}</ul>
      ${residents.length ? '' : empty('No residents match these filters.')}`;
        prevCells = new Map(g.residents.flatMap((r) => g.rules.map((rule) => [`${r.id}|${rule.code}`, JSON.stringify(r.cells[rule.code] ?? null)])));
        ctx.main.querySelector('[data-dept]').innerHTML = scope === 'department' ? `
    <div class="two-col">
      <section class="card"><h3>Residents needing support</h3>${needSupport.length ? `<ul class="plain">${needSupport.map((r) => `<li>${esc(r.name)} — ${r.below_mpl ? r.below_mpl + ' below MPL' : ''} ${Object.values(r.cells).reduce((n, c) => n + c.overdue, 0)} overdue</li>`).join('')}</ul>` : '<p class="muted">None flagged.</p>'}</section>
      <section class="card"><h3>Who is delaying</h3><p>Evaluator-side: <b>${g.delays.evaluator}</b> · Resident-side: <b>${g.delays.resident}</b></p></section>
    </div>
    <section class="card"><h3>Evaluator workload</h3>${g.workload.length ? `<table class="simple"><thead><tr><th>Evaluator</th><th>Pending</th><th>In progress</th><th>Overdue</th><th>Oldest</th></tr></thead><tbody>${g.workload.map((w) => `<tr><td>${esc(w.evaluator)}</td><td>${w.pending}</td><td>${w.in_progress}</td><td>${w.overdue}</td><td>${w.oldest_days ?? 0} d</td></tr>`).join('')}</tbody></table>` : '<p class="muted">No open work.</p>'}</section>
    <section class="card"><h3>Unassigned requests</h3>${g.unassigned.length ? `<ul class="rows">${g.unassigned.map((u) => `<li class="row"><div class="row-main"><div class="row-title">${esc(u.resident)} — ${esc(u.title)} <span class="code">${esc(u.request_code)}</span></div>
      <div class="row-meta">${badge(statusLabel(u.status), 'warn')} ${u.reason ? '“' + esc(u.reason) + '”' : ''}</div></div><div class="row-action"><button class="btn" data-reassign="${esc(u.id)}" data-rv="${u.row_version}">Reassign</button></div></li>`).join('')}</ul>` : '<p class="muted">None.</p>'}</section>
    <section class="card"><h3>Overdue signatures</h3>${g.overdue_signatures.length ? `<ul class="plain">${g.overdue_signatures.map((o) => `<li><a href="#/item/${esc(o.id)}">${esc(o.request_code)}</a> · ${esc(o.evaluator)} → ${esc(o.resident)} · due ${fmtDate(o.due_on)} (${esc(statusLabel(o.status))})</li>`).join('')}</ul>` : '<p class="muted">None.</p>'}</section>` : '';
        if (act) {
            lastAct = act;
            paintActivity();
            seen = new Set(act.map((x) => `${x.at}|${x.kind}|${x.action}|${x.request_code ?? x.title}`));
        }
        updatedAt = Date.now();
        const up = ctx.main.querySelector('[data-updated]');
        if (up)
            up.textContent = `Updated ${fmtTime(new Date(updatedAt))}`;
        ctx.main.querySelectorAll('[data-cell]').forEach((b) => b.addEventListener('click', () => {
            const [rid, rule] = b.dataset.cell.split('|');
            drill(ctx, rid, rule, g.residents.find((x) => x.id === rid)?.name ?? '', refresh);
        }));
        ctx.main.querySelectorAll('[data-resident]').forEach((a) => a.addEventListener('click', (e) => { e.preventDefault(); residentSheet(a.dataset.resident); }));
        ctx.main.querySelectorAll('[data-reassign]').forEach((b) => b.addEventListener('click', () => reassign(ctx, b.dataset.reassign, Number(b.dataset.rv), refresh)));
    };
    const refresh = async () => {
        const [g, act] = await Promise.all([rpc('officer_grid', filters), act0 ? rpc('officer_activity', { limit: 20 }).catch(() => null) : Promise.resolve(null)]);
        paint(g, act);
    };
    paint(g0, act0);
    // keep "2 min ago" honest between updates
    const tick = window.setInterval(() => { if (!document.body.contains(pill)) {
        window.clearInterval(tick);
        return;
    } paintActivity(); }, 30000);
    ctx.main.querySelector('#filters').addEventListener('change', (e) => {
        const f = new FormData(e.currentTarget);
        const qs = new URLSearchParams();
        f.forEach((v, k) => { if (v)
            qs.set(k, String(v)); });
        ctx.go(`${scope === 'mentees' ? '#/c/mentees' : '#/o/dept'}?${qs}`);
    });
    ctx.live(refresh);
}
async function drill(ctx, residentId, rule, name, after) {
    const rows = await rpc('officer_cell', { resident_id: residentId, rule_code: rule });
    await sheet(`${name} — ${rule}`, rows.length ? `<ul class="rows">${rows.map((q) => `<li class="row"><div class="row-main">
      <div class="row-title">M${q.month_no}${q.slot > 1 ? ' #' + q.slot : ''} · due ${fmtDate(q.due_on)} ${badge(statusLabel(q.status), q.status === 'completed' ? 'ok' : q.status === 'open' && q.due_on < todayManila() ? 'bad' : 'neutral')}</div>
      ${q.exemption_reason ? `<div class="row-meta">Exempt: ${esc(q.exemption_reason)}</div>` : ''}
      ${q.attempts.map((a) => `<div class="row-meta"><a href="#/item/${esc(a.id)}" data-close>${esc(a.request_code)}</a> · ${esc(a.evaluator)} · ${esc(statusLabel(a.status))} ${outcomeBadge(a.outcome)} ${a.credited ? badge('Credited', 'ok') : ''}</div>`).join('') || '<div class="row-meta muted">No attempts yet.</div>'}
    </div>${q.status === 'open' && ctx.ws === 'officer' ? `<div class="row-action"><button class="btn btn-ghost" data-exempt="${esc(q.requirement_id)}">Exempt…</button></div>` : ''}</li>`).join('')}</ul>` : empty('No requirement instances.'), (root, close) => root.querySelectorAll('[data-exempt]').forEach((b) => b.addEventListener('click', async () => {
        const reason = prompt('Document the reason for this exemption (it is kept with the record):');
        if (!reason)
            return;
        try {
            await rpc('exempt_requirement', { id: b.dataset.exempt, reason });
            toast('Exemption recorded.');
            close();
            await after();
        }
        catch (x) {
            toast(x.message, 'error');
        }
    })));
}
async function residentSheet(id) {
    const [h, ref, people] = await Promise.all([rpc('resident_home', { resident_id: id }), rpc('reference_data'), rpc('admin_people').catch(() => [])]);
    const staff = people.filter((p) => p.id !== id && p.roles.some((r) => ['consultant', 'training_core', 'training_officer', 'section_head', 'chair'].includes(r.role)));
    const staffOpts = staff.map((p) => `<option value="${esc(p.id)}">${esc(p.full_name)}</option>`).join('');
    await sheet(h.resident.full_name, `<p class="muted">${esc(h.resident.resident_code)} · YL ${ROMAN[h.resident.year_level] ?? '—'} · ${esc(h.rotation?.area ?? 'no rotation today')}</p>
    <div class="actions"><a class="btn" href="print.html#portfolio=${esc(id)}" target="_blank" rel="noopener">Printable portfolio</a><a class="btn btn-ghost" href="#/dops?resident=${esc(id)}" data-close>DOPS record</a></div>
    <h3>Open items</h3><ul class="plain">${h.items.map((i) => `<li>${esc(i.title)} ${i.request_code ? esc(i.request_code) : 'M' + i.month_no} — ${esc(i.status ? statusLabel(i.status) : i.overdue ? 'Overdue' : 'Open')}</li>`).join('') || '<li class="muted">None</li>'}</ul>
    <h3>Released</h3><ul class="plain">${h.released.map((r) => `<li><a href="#/item/${esc(r.id)}" data-close>${esc(r.title)} ${esc(r.request_code)}</a> · ${fmtDate(r.released_at)}</li>`).join('') || '<li class="muted">None</li>'}</ul>
    <details class="card"><summary>Assign a rotation</summary><form id="rot">
      <label class="field"><span class="label">Area</span><select name="area_code">${ref.areas.map((a) => `<option value="${esc(a.code)}">${esc(a.name)}</option>`).join('')}</select></label>
      <label class="field"><span class="label">Starts</span><input type="date" name="starts_on" required></label><label class="field"><span class="label">Ends</span><input type="date" name="ends_on" required></label>
      <label class="field"><span class="label">Named supervisor</span><select name="supervisor_id"><option value="">None</option>${staffOpts}</select></label>
      <button class="btn btn-primary">Assign rotation</button></form></details>
    <details class="card"><summary>Assign an evaluator or mentor</summary><form id="sup">
      <label class="field"><span class="label">Person</span><select name="supervisor_id">${staffOpts}</select></label>
      <label class="field"><span class="label">Relation</span><select name="relation"><option value="evaluator">Evaluator</option><option value="mentor">Mentor (Training Core)</option></select></label>
      <label class="field"><span class="label">From</span><input type="date" name="starts_on" required></label><label class="field"><span class="label">To</span><input type="date" name="ends_on" required></label>
      <button class="btn btn-primary">Assign</button></form></details>`, (root) => {
        const send = (sel, fn) => root.querySelector(sel)?.addEventListener('submit', async (e) => {
            e.preventDefault();
            const d = Object.fromEntries(new FormData(e.target));
            if (d.supervisor_id === '')
                delete d.supervisor_id;
            try {
                await rpc(fn, { ...d, resident_id: id });
                toast('Saved.');
                e.target.reset();
            }
            catch (x) {
                toast(x.message, 'error');
            }
        });
        send('#rot', 'admin_assign_rotation');
        send('#sup', 'admin_assign_supervision');
    });
}
async function reassign(ctx, id, rv, after) {
    const a = await rpc('get_assessment', { id });
    const evs = await rpc('eligible_evaluators', { resident_id: a.resident.id, on: a.encounter_date });
    await sheet(`Reassign ${a.request_code}`, `<form id="ra">${evs.filter((e) => e.id !== a.evaluator.id).map((e, i) => `<label class="radio-card"><input type="radio" name="ev" value="${esc(e.id)}" ${i === 0 ? 'checked' : ''}><span><b>${esc(e.full_name)}</b></span></label>`).join('') || '<p>No other assigned evaluator for this resident.</p>'}
    <label class="field"><span class="label">Reason</span><input name="reason" required></label><button class="btn btn-primary btn-block">Reassign</button></form>`, (root, close) => {
        root.querySelector('#ra').addEventListener('submit', async (e) => {
            e.preventDefault();
            const f = new FormData(e.target);
            try {
                await rpc('reassign_assessment', { id, row_version: rv, evaluator_id: f.get('ev'), reason: f.get('reason') });
                toast('Reassigned.');
                close();
                await after();
            }
            catch (x) {
                toast(x.message, 'error');
            }
        });
    });
}
async function config(ctx) {
    const [ref, reg] = await Promise.all([rpc('reference_data'), rpc('source_register')]);
    ctx.main.innerHTML = `<h2 class="section-title">Configuration</h2>
    <section class="card"><h3>Settings</h3><p class="hint">Rules the forms do not state are kept as <b>proposed</b> until the department confirms them.</p>
      <ul class="rows">${Object.entries(ref.settings).map(([k, s]) => `<li class="row"><div class="row-main"><div class="row-title">${esc(k)} ${badge(s.status, s.status === 'confirmed' ? 'ok' : 'warn')}</div>
        <div class="row-meta">${esc(s.note ?? '')}</div><code class="small">${esc(JSON.stringify(s.value))}</code></div></li>`).join('')}</ul></section>
    <section class="card"><h3>Templates</h3><p class="hint">A template is used for real records only after its review flags are resolved and it is published. Demo mode allows unpublished templates.</p>
      <table class="simple"><thead><tr><th>Form</th><th>Template</th><th>Review</th><th>Open flags</th></tr></thead><tbody>${ref.templates.map((t) => `<tr><td>${esc(t.form_no)}</td><td>${esc(t.title)}<br><small class="muted">${esc(t.code)}</small></td><td>${badge(String(t.review_status).replace(/_/g, ' '), t.review_status === 'published' ? 'ok' : 'warn')}</td><td><button class="link" data-flags="${esc(t.code)}">${t.open_flags}</button></td></tr>`).join('')}</tbody></table></section>
    <section class="card"><h3>Source register</h3><table class="simple"><thead><tr><th>File</th><th>Printed</th><th>File no.</th><th>Pages</th><th>Edition</th><th>Template</th><th>Status</th></tr></thead><tbody>${reg.map((s) => `<tr><td class="wrap">${esc(s.filename)}</td><td>${esc(s.printed_label ?? '—')}</td><td>${esc(s.filename_number ?? '—')}</td><td>${s.pages ?? '—'}</td><td>${esc(s.edition ?? '—')}</td><td>${esc(s.template_code ?? '—')}</td><td>${esc(String(s.review_status).replace(/_/g, ' '))}</td></tr>`).join('')}</tbody></table></section>`;
    ctx.main.querySelectorAll('[data-flags]').forEach((b) => b.addEventListener('click', async () => {
        const flags = await rpc('template_flags', { code: b.dataset.flags });
        await sheet(`Review flags — ${b.dataset.flags}`, flags.length ? `<ol class="plain">${flags.map((f) => `<li>${esc(f.note)} ${badge(f.status, f.status === 'open' ? 'warn' : 'ok')}</li>`).join('')}</ol>` : empty('No flags.'));
    }));
}
async function reports(ctx) {
    ctx.main.innerHTML = `<h2 class="section-title">Reports</h2>
    <p class="hint">Exports are UNOFFICIAL DRAFT outputs, generated with the same access checks as the screens. They make no claim of accreditation or legal validity.</p>
    <section class="card"><h3>CSV exports</h3><div class="actions">
      <button class="btn" data-export="requirements">Requirement grid (CSV)</button>
      <button class="btn" data-export="assessments">Evaluation register (CSV)</button></div></section>`;
    ctx.main.querySelectorAll('[data-export]').forEach((b) => b.addEventListener('click', async () => {
        try {
            const out = await rpc('export_csv', { kind: b.dataset.export });
            const blob = new Blob([out.csv], { type: 'text/csv' });
            const a = document.createElement('a');
            a.href = URL.createObjectURL(blob);
            a.download = out.filename;
            a.click();
            setTimeout(() => URL.revokeObjectURL(a.href), 2000);
        }
        catch (x) {
            toast(x.message, 'error');
        }
    }));
    void fmtDateTime;
}
