// Training Officer (department) and Training Core (assigned residents): requirement grid with drill-down,
// workload, unassigned requests, delays, configuration review and exports.
import { rpc } from './api.js';
import { esc, fmtDate, fmtDateTime, toast, sheet, empty, statusLabel, badge, outcomeBadge } from './dom.js';
import type { Ctx } from './app.js';

const ROMAN = ['', 'I', 'II', 'III'];

export async function screen(ctx: Ctx, tab: string) {
  if (tab === 'dept') return grid(ctx, 'department');
  if (tab === 'config') return config(ctx);
  if (tab === 'reports') return reports(ctx);
}
export async function mentees(ctx: Ctx) { return grid(ctx, 'mentees'); }

function cellHtml(c: any): string {
  if (!c) return '<span class="muted">—</span>';
  const tone = c.overdue ? 'bad' : c.done_due >= c.due && c.due > 0 ? 'ok' : 'neutral';
  return `<span class="cell cell-${tone}" title="${c.done_due} of ${c.due} due to date completed · ${c.done} of ${c.year} for the year${c.overdue ? ` · ${c.overdue} overdue` : ''}${c.exempt ? ` · ${c.exempt} exempt` : ''}">
    <b>${c.done_due}/${c.due}</b><small>to date</small><small>${c.done}/${c.year} yr</small>${c.overdue ? `<em>${c.overdue} late</em>` : ''}</span>`;
}

async function grid(ctx: Ctx, scope: string) {
  const p = ctx.params;
  const filters: Record<string, string> = {};
  for (const k of ['year_level', 'month_no', 'area_code', 'evaluator_id']) { const v = p.get(k); if (v) filters[k] = v; }
  const onlyOverdue = p.get('status') === 'overdue';
  const [g, ref] = await Promise.all([rpc('officer_grid', filters), rpc('reference_data')]);
  const residents = onlyOverdue ? g.residents.filter((r: any) => Object.values(r.cells).some((c: any) => c.overdue)) : g.residents;
  const needSupport = g.residents.filter((r: any) => r.below_mpl > 0 || Object.values(r.cells).reduce((n: number, c: any) => n + c.overdue, 0) >= 3);
  const LBL: Record<string, string> = { year_level: 'Year level', month_no: 'Training month', area_code: 'Rotation', evaluator_id: 'Evaluator', status: 'Status' };
  const sel = (name: string, opts: [string, string][]) => `<label class="field inline"><span class="label">${LBL[name]}</span><select name="${name}"><option value="">All</option>${opts.map(([v, l]) => `<option value="${esc(v)}" ${p.get(name) === v ? 'selected' : ''}>${esc(l)}</option>`).join('')}</select></label>`;
  ctx.main.innerHTML = `<h2 class="section-title">${scope === 'mentees' ? 'My residents' : 'Department'} <small class="muted">${esc(g.academic_year?.label ?? '')}</small></h2>
    <p class="hint">Each cell: completed / due to date, then completed / full year. No ranking is shown. Draft rules await departmental confirmation.</p>
    <form class="filters" id="filters">
      ${sel('year_level', [['1', 'YL I'], ['2', 'YL II'], ['3', 'YL III']])}
      ${sel('month_no', Array.from({ length: 12 }, (_, i) => [String(i + 1), `M${i + 1}`] as [string, string]))}
      ${sel('area_code', ref.areas.map((a: any) => [a.code, a.name]))}
      ${scope === 'department' ? sel('evaluator_id', g.workload.map((w: any) => [w.evaluator_id, w.evaluator])) : ''}
      ${sel('status', [['overdue', 'Has overdue items']])}
    </form>
    <section class="grid-wrap">
      <table class="grid"><thead><tr><th scope="col">Resident</th>${g.rules.map((r: any) => `<th scope="col">${esc(r.label)}${r.status !== 'confirmed' ? '<sup title="draft rule">*</sup>' : ''}</th>`).join('')}</tr></thead>
      <tbody>${residents.map((r: any) => `<tr><th scope="row"><a href="#/o/resident?id=${esc(r.id)}" data-resident="${esc(r.id)}">${esc(r.name)}</a><small>YL ${ROMAN[r.year_level] ?? '—'}${r.rotation ? ' · ' + esc(r.rotation) : ''}${r.below_mpl ? ' · ' + r.below_mpl + ' below MPL' : ''}</small></th>
        ${g.rules.map((rule: any) => `<td><button class="cell-btn" data-cell="${esc(r.id)}|${esc(rule.code)}" aria-label="${esc(r.name)} ${esc(rule.label)}">${cellHtml(r.cells[rule.code])}</button></td>`).join('')}</tr>`).join('')}</tbody></table>
      <ul class="grid-cards">${residents.map((r: any) => `<li class="card"><div class="title-row"><b>${esc(r.name)}</b><span class="muted">YL ${ROMAN[r.year_level] ?? '—'}${r.rotation ? ' · ' + esc(r.rotation) : ''}</span></div>
        <div class="chips">${g.rules.map((rule: any) => `<button class="chip-btn" data-cell="${esc(r.id)}|${esc(rule.code)}"><span>${esc(rule.label)}</span>${cellHtml(r.cells[rule.code])}</button>`).join('')}</div></li>`).join('')}</ul>
      ${residents.length ? '' : empty('No residents match these filters.')}
    </section>
    ${scope === 'department' ? `
    <div class="two-col">
      <section class="card"><h3>Residents needing support</h3>${needSupport.length ? `<ul class="plain">${needSupport.map((r: any) => `<li>${esc(r.name)} — ${r.below_mpl ? r.below_mpl + ' below MPL' : ''} ${Object.values(r.cells).reduce((n: number, c: any) => n + c.overdue, 0)} overdue</li>`).join('')}</ul>` : '<p class="muted">None flagged.</p>'}</section>
      <section class="card"><h3>Who is delaying</h3><p>Evaluator-side: <b>${g.delays.evaluator}</b> · Resident-side: <b>${g.delays.resident}</b></p></section>
    </div>
    <section class="card"><h3>Evaluator workload</h3>${g.workload.length ? `<table class="simple"><thead><tr><th>Evaluator</th><th>Pending</th><th>In progress</th><th>Overdue</th><th>Oldest</th></tr></thead><tbody>${g.workload.map((w: any) =>
      `<tr><td>${esc(w.evaluator)}</td><td>${w.pending}</td><td>${w.in_progress}</td><td>${w.overdue}</td><td>${w.oldest_days ?? 0} d</td></tr>`).join('')}</tbody></table>` : '<p class="muted">No open work.</p>'}</section>
    <section class="card"><h3>Unassigned requests</h3>${g.unassigned.length ? `<ul class="rows">${g.unassigned.map((u: any) => `<li class="row"><div class="row-main"><div class="row-title">${esc(u.resident)} — ${esc(u.title)} <span class="code">${esc(u.request_code)}</span></div>
      <div class="row-meta">${badge(statusLabel(u.status), 'warn')} ${u.reason ? '“' + esc(u.reason) + '”' : ''}</div></div><div class="row-action"><button class="btn" data-reassign="${esc(u.id)}" data-rv="${u.row_version}">Reassign</button></div></li>`).join('')}</ul>` : '<p class="muted">None.</p>'}</section>
    <section class="card"><h3>Overdue signatures</h3>${g.overdue_signatures.length ? `<ul class="plain">${g.overdue_signatures.map((o: any) => `<li><a href="#/item/${esc(o.id)}">${esc(o.request_code)}</a> · ${esc(o.evaluator)} → ${esc(o.resident)} · due ${fmtDate(o.due_on)} (${esc(statusLabel(o.status))})</li>`).join('')}</ul>` : '<p class="muted">None.</p>'}</section>` : ''}`;

  ctx.main.querySelector('#filters')!.addEventListener('change', (e) => {
    const f = new FormData(e.currentTarget as HTMLFormElement); const qs = new URLSearchParams();
    f.forEach((v, k) => { if (v) qs.set(k, String(v)); });
    ctx.go(`${scope === 'mentees' ? '#/c/mentees' : '#/o/dept'}?${qs}`);
  });
  ctx.main.querySelectorAll<HTMLElement>('[data-cell]').forEach((b) => b.addEventListener('click', () => {
    const [rid, rule] = b.dataset.cell!.split('|'); drill(ctx, rid, rule, g.residents.find((x: any) => x.id === rid)?.name ?? '');
  }));
  ctx.main.querySelectorAll<HTMLElement>('[data-resident]').forEach((a) => a.addEventListener('click', (e) => { e.preventDefault(); residentSheet(a.dataset.resident!); }));
  ctx.main.querySelectorAll<HTMLElement>('[data-reassign]').forEach((b) => b.addEventListener('click', () => reassign(ctx, b.dataset.reassign!, Number(b.dataset.rv))));
}

async function drill(ctx: Ctx, residentId: string, rule: string, name: string) {
  const rows = await rpc<any[]>('officer_cell', { resident_id: residentId, rule_code: rule });
  await sheet(`${name} — ${rule}`, rows.length ? `<ul class="rows">${rows.map((q) => `<li class="row"><div class="row-main">
      <div class="row-title">M${q.month_no}${q.slot > 1 ? ' #' + q.slot : ''} · due ${fmtDate(q.due_on)} ${badge(statusLabel(q.status), q.status === 'completed' ? 'ok' : q.status === 'open' && q.due_on < new Date().toISOString().slice(0, 10) ? 'bad' : 'neutral')}</div>
      ${q.exemption_reason ? `<div class="row-meta">Exempt: ${esc(q.exemption_reason)}</div>` : ''}
      ${q.attempts.map((a: any) => `<div class="row-meta"><a href="#/item/${esc(a.id)}" data-close>${esc(a.request_code)}</a> · ${esc(a.evaluator)} · ${esc(statusLabel(a.status))} ${outcomeBadge(a.outcome)} ${a.credited ? badge('Credited', 'ok') : ''}</div>`).join('') || '<div class="row-meta muted">No attempts yet.</div>'}
    </div>${q.status === 'open' && ctx.ws === 'officer' ? `<div class="row-action"><button class="btn btn-ghost" data-exempt="${esc(q.requirement_id)}">Exempt…</button></div>` : ''}</li>`).join('')}</ul>` : empty('No requirement instances.'),
    (root, close) => root.querySelectorAll<HTMLElement>('[data-exempt]').forEach((b) => b.addEventListener('click', async () => {
      const reason = prompt('Document the reason for this exemption (it is kept with the record):');
      if (!reason) return;
      try { await rpc('exempt_requirement', { id: b.dataset.exempt, reason }); toast('Exemption recorded.'); close(); await grid(ctx, 'department'); } catch (x) { toast((x as Error).message, 'error'); }
    })));
}

async function residentSheet(id: string) {
  const [h, ref, people] = await Promise.all([rpc('resident_home', { resident_id: id }), rpc('reference_data'), rpc<any[]>('admin_people').catch(() => [])]);
  const staff = people.filter((p: any) => p.id !== id && p.roles.some((r: any) => ['consultant', 'training_core', 'training_officer', 'section_head', 'chair'].includes(r.role)));
  const staffOpts = staff.map((p: any) => `<option value="${esc(p.id)}">${esc(p.full_name)}</option>`).join('');
  await sheet(h.resident.full_name, `<p class="muted">${esc(h.resident.resident_code)} · YL ${ROMAN[h.resident.year_level] ?? '—'} · ${esc(h.rotation?.area ?? 'no rotation today')}</p>
    <div class="actions"><a class="btn" href="print.html#portfolio=${esc(id)}" target="_blank" rel="noopener">Printable portfolio</a><a class="btn btn-ghost" href="#/dops?resident=${esc(id)}" data-close>DOPS record</a></div>
    <h3>Open items</h3><ul class="plain">${h.items.map((i: any) => `<li>${esc(i.title)} ${i.request_code ? esc(i.request_code) : 'M' + i.month_no} — ${esc(i.status ? statusLabel(i.status) : i.overdue ? 'Overdue' : 'Open')}</li>`).join('') || '<li class="muted">None</li>'}</ul>
    <h3>Released</h3><ul class="plain">${h.released.map((r: any) => `<li><a href="#/item/${esc(r.id)}" data-close>${esc(r.title)} ${esc(r.request_code)}</a> · ${fmtDate(r.released_at)}</li>`).join('') || '<li class="muted">None</li>'}</ul>
    <details class="card"><summary>Assign a rotation</summary><form id="rot">
      <label class="field"><span class="label">Area</span><select name="area_code">${ref.areas.map((a: any) => `<option value="${esc(a.code)}">${esc(a.name)}</option>`).join('')}</select></label>
      <label class="field"><span class="label">Starts</span><input type="date" name="starts_on" required></label><label class="field"><span class="label">Ends</span><input type="date" name="ends_on" required></label>
      <label class="field"><span class="label">Named supervisor</span><select name="supervisor_id"><option value="">None</option>${staffOpts}</select></label>
      <button class="btn btn-primary">Assign rotation</button></form></details>
    <details class="card"><summary>Assign an evaluator or mentor</summary><form id="sup">
      <label class="field"><span class="label">Person</span><select name="supervisor_id">${staffOpts}</select></label>
      <label class="field"><span class="label">Relation</span><select name="relation"><option value="evaluator">Evaluator</option><option value="mentor">Mentor (Training Core)</option></select></label>
      <label class="field"><span class="label">From</span><input type="date" name="starts_on" required></label><label class="field"><span class="label">To</span><input type="date" name="ends_on" required></label>
      <button class="btn btn-primary">Assign</button></form></details>`, (root) => {
    const send = (sel: string, fn: string) => root.querySelector(sel)?.addEventListener('submit', async (e) => {
      e.preventDefault(); const d = Object.fromEntries(new FormData(e.target as HTMLFormElement)) as any;
      if (d.supervisor_id === '') delete d.supervisor_id;
      try { await rpc(fn, { ...d, resident_id: id }); toast('Saved.'); (e.target as HTMLFormElement).reset(); } catch (x) { toast((x as Error).message, 'error'); }
    });
    send('#rot', 'admin_assign_rotation'); send('#sup', 'admin_assign_supervision');
  });
}

async function reassign(ctx: Ctx, id: string, rv: number) {
  const a = await rpc('get_assessment', { id });
  const evs = await rpc<any[]>('eligible_evaluators', { resident_id: a.resident.id, on: a.encounter_date });
  await sheet(`Reassign ${a.request_code}`, `<form id="ra">${evs.filter((e) => e.id !== a.evaluator.id).map((e, i) => `<label class="radio-card"><input type="radio" name="ev" value="${esc(e.id)}" ${i === 0 ? 'checked' : ''}><span><b>${esc(e.full_name)}</b></span></label>`).join('') || '<p>No other assigned evaluator for this resident.</p>'}
    <label class="field"><span class="label">Reason</span><input name="reason" required></label><button class="btn btn-primary btn-block">Reassign</button></form>`, (root, close) => {
    root.querySelector('#ra')!.addEventListener('submit', async (e) => {
      e.preventDefault(); const f = new FormData(e.target as HTMLFormElement);
      try { await rpc('reassign_assessment', { id, row_version: rv, evaluator_id: f.get('ev'), reason: f.get('reason') }); toast('Reassigned.'); close(); await grid(ctx, 'department'); }
      catch (x) { toast((x as Error).message, 'error'); }
    });
  });
}

async function config(ctx: Ctx) {
  const [ref, reg] = await Promise.all([rpc('reference_data'), rpc<any[]>('source_register')]);
  ctx.main.innerHTML = `<h2 class="section-title">Configuration</h2>
    <section class="card"><h3>Settings</h3><p class="hint">Rules the forms do not state are kept as <b>proposed</b> until the department confirms them.</p>
      <ul class="rows">${Object.entries(ref.settings).map(([k, s]: [string, any]) => `<li class="row"><div class="row-main"><div class="row-title">${esc(k)} ${badge(s.status, s.status === 'confirmed' ? 'ok' : 'warn')}</div>
        <div class="row-meta">${esc(s.note ?? '')}</div><code class="small">${esc(JSON.stringify(s.value))}</code></div></li>`).join('')}</ul></section>
    <section class="card"><h3>Templates</h3><p class="hint">A template is used for real records only after its review flags are resolved and it is published. Demo mode allows unpublished templates.</p>
      <table class="simple"><thead><tr><th>Form</th><th>Template</th><th>Review</th><th>Open flags</th></tr></thead><tbody>${ref.templates.map((t: any) =>
        `<tr><td>${esc(t.form_no)}</td><td>${esc(t.title)}<br><small class="muted">${esc(t.code)}</small></td><td>${badge(String(t.review_status).replace(/_/g, ' '), t.review_status === 'published' ? 'ok' : 'warn')}</td><td><button class="link" data-flags="${esc(t.code)}">${t.open_flags}</button></td></tr>`).join('')}</tbody></table></section>
    <section class="card"><h3>Source register</h3><table class="simple"><thead><tr><th>File</th><th>Printed</th><th>File no.</th><th>Pages</th><th>Edition</th><th>Template</th><th>Status</th></tr></thead><tbody>${reg.map((s) =>
      `<tr><td class="wrap">${esc(s.filename)}</td><td>${esc(s.printed_label ?? '—')}</td><td>${esc(s.filename_number ?? '—')}</td><td>${s.pages ?? '—'}</td><td>${esc(s.edition ?? '—')}</td><td>${esc(s.template_code ?? '—')}</td><td>${esc(String(s.review_status).replace(/_/g, ' '))}</td></tr>`).join('')}</tbody></table></section>`;
  ctx.main.querySelectorAll<HTMLElement>('[data-flags]').forEach((b) => b.addEventListener('click', async () => {
    const flags = await rpc<any[]>('template_flags', { code: b.dataset.flags });
    await sheet(`Review flags — ${b.dataset.flags}`, flags.length ? `<ol class="plain">${flags.map((f) => `<li>${esc(f.note)} ${badge(f.status, f.status === 'open' ? 'warn' : 'ok')}</li>`).join('')}</ol>` : empty('No flags.'));
  }));
}

async function reports(ctx: Ctx) {
  ctx.main.innerHTML = `<h2 class="section-title">Reports</h2>
    <p class="hint">Exports are UNOFFICIAL DRAFT outputs, generated with the same access checks as the screens. They make no claim of accreditation or legal validity.</p>
    <section class="card"><h3>CSV exports</h3><div class="actions">
      <button class="btn" data-export="requirements">Requirement grid (CSV)</button>
      <button class="btn" data-export="assessments">Evaluation register (CSV)</button></div></section>`;
  ctx.main.querySelectorAll<HTMLElement>('[data-export]').forEach((b) => b.addEventListener('click', async () => {
    try {
      const out = await rpc('export_csv', { kind: b.dataset.export });
      const blob = new Blob([out.csv], { type: 'text/csv' });
      const a = document.createElement('a'); a.href = URL.createObjectURL(blob); a.download = out.filename; a.click();
      setTimeout(() => URL.revokeObjectURL(a.href), 2000);
    } catch (x) { toast((x as Error).message, 'error'); }
  }));
  void fmtDateTime;
}
