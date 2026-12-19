// Printable single evaluation, built from the signed version only, with its source reference. Same access checks as the screens.
import { rpc } from './api.js';
import { esc, fmtDate, fmtDateTime } from './dom.js';
import { renderForm, summary } from './form.js';
import { renderFilled, fitText, continuation, fromAssessment, fromSubmission, fromContract, hasLayout } from './pdfform.js';
async function portfolio(doc, residentId) {
    const h = await rpc('resident_home', { resident_id: residentId });
    // every released, signed record that has an original-form layout is printed on its form; the rest as summaries
    const forms = [];
    const rest = [];
    for (const r of h.released) {
        const a = await rpc('get_assessment', { id: r.id });
        const d = fromAssessment(a);
        if (d && (await hasLayout(a.template_code)))
            forms.push(d);
        else
            rest.push(r);
    }
    const subs = (await rpc('list_submissions', {})).filter((x) => x.status === 'reviewed' && x.resident === h.resident.full_name);
    for (const s of subs) {
        const def = (await rpc('get_template', { code: s.template_code })).definition;
        forms.push(fromSubmission(s, def, s.year_level));
    }
    if (!rest.length) {
        await filled(doc, forms, `Resident portfolio — ${h.resident.full_name} (${h.resident.resident_code})`);
        return;
    }
    const parts = [`<p class="watermark">UNOFFICIAL DRAFT — NOT AN OFFICIAL PCP DOCUMENT</p>
    <div class="letterhead"><b>ILOILO DOCTORS’ HOSPITAL, INC.</b>DEPARTMENT OF INTERNAL MEDICINE<br>West Avenue, Molo, Iloilo City</div>
    <h1 style="text-align:center;font-size:1.1rem">Resident portfolio — ${esc(h.resident.full_name)} (${esc(h.resident.resident_code)})</h1>
    <p>Year level ${['', 'I', 'II', 'III'][h.resident.year_level] ?? '—'} · progress ${h.progress.totals.done}/${h.progress.totals.full_year} requirements for the year (${h.progress.totals.done_due_to_date}/${h.progress.totals.due_to_date} due to date).</p>`];
    for (const r of rest) {
        const a = await rpc('get_assessment', { id: r.id });
        const v = a.versions[a.versions.length - 1];
        if (!v)
            continue;
        parts.push(`<section style="page-break-before:always"><h2 style="font-size:1rem">${esc(a.template.definition.title)} — ${esc(a.request_code)}</h2>
      <p class="muted">${esc(a.template.definition.printed_label ?? '')} · source ${esc(a.template.definition.source_file)} · ${fmtDate(a.encounter_date)} · evaluator ${esc(a.evaluator.full_name)}</p>
      ${renderForm(a.template.definition, v.responses, { editable: false, skill: a.skill_key })}${summary(a.template.definition, v.responses, v.computed)}
      <p class="small">${a.signatures.filter((s) => s.version === v.version).map((s) => `${esc(s.kind)}: ${esc(s.name)} (${esc(s.role)}) ${fmtDateTime(s.signed_at)}`).join(' · ')}</p></section>`);
    }
    parts.push(`<p class="foot">Printed ${fmtDateTime(new Date().toISOString())} (Asia/Manila). Only released, signed records are included.</p><p class="noprint"><button class="btn btn-primary" onclick="window.print()">Print</button></p>`);
    doc.innerHTML = parts.join('');
}
async function filled(doc, list, title) {
    doc.innerHTML = `<div class="noprint hint-box"><p><b>${esc(title)}</b></p>
    <p class="hint">Printed on the original form. To save a PDF: tap <b>Print / Save as PDF</b>; on iPhone, in the print preview tap Share → <b>Save to Files</b>.</p>
    <button class="btn btn-primary" id="printbtn">Print / Save as PDF</button></div><div class="pages" id="pages"></div>`;
    const pages = doc.querySelector('#pages');
    for (const d of list) {
        const wrap = document.createElement('div');
        wrap.className = 'pages';
        wrap.innerHTML = await renderFilled(d);
        pages.append(wrap);
        await Promise.all(Array.from(wrap.querySelectorAll('img')).map((i) => i.complete ? null : new Promise((r) => { i.onload = r; i.onerror = r; })));
        const cont = continuation(d, fitText(wrap, d));
        if (cont)
            wrap.insertAdjacentHTML('beforeend', cont);
    }
    const scale = () => {
        const avail = Math.min(document.documentElement.clientWidth - 16, 900);
        pages.querySelectorAll('.pg').forEach((p) => { p.style.zoom = String(Math.min(1, avail / p.offsetWidth)); });
    };
    scale();
    window.addEventListener('resize', scale);
    window.addEventListener('beforeprint', () => pages.querySelectorAll('.pg').forEach((p) => { p.style.zoom = '1'; }));
    window.addEventListener('afterprint', scale);
    doc.querySelector('#printbtn').addEventListener('click', () => window.print());
    document.body.dataset.ready = 'true';
}
async function main() {
    const doc = document.getElementById('doc');
    const id = location.hash.slice(1);
    if (id.startsWith('form=')) {
        try {
            const a = await rpc('get_assessment', { id: id.slice(5) });
            const d = fromAssessment(a);
            if (!d) {
                doc.innerHTML = '<p>This evaluation has not been signed yet, so there is nothing to print.</p>';
                return;
            }
            if (!(await hasLayout(a.template_code))) {
                location.hash = id.slice(5);
                location.reload();
                return;
            }
            await filled(doc, [d], `${a.template.definition.title} — ${a.request_code}`);
        }
        catch (e) {
            doc.innerHTML = `<p class="state state-error">${esc(e.message)}</p>`;
        }
        return;
    }
    if (id.startsWith('contract=')) {
        try {
            const c = await rpc('get_contract', { id: id.slice(9) });
            await filled(doc, [fromContract(c, c.year_level)], `${c.title} — ${c.resident}`);
        }
        catch (e) {
            doc.innerHTML = `<p class="state state-error">${esc(e.message)}</p>`;
        }
        return;
    }
    if (id.startsWith('sub=')) {
        try {
            const subs = await rpc('list_submissions', {});
            const s = subs.find((x) => x.id === id.slice(4));
            if (!s)
                throw new Error('Submission not found.');
            const def = (await rpc('get_template', { code: s.template_code })).definition;
            await filled(doc, [fromSubmission(s, def, s.year_level)], def.title);
        }
        catch (e) {
            doc.innerHTML = `<p class="state state-error">${esc(e.message)}</p>`;
        }
        return;
    }
    if (id.startsWith('portfolio=')) {
        try {
            await portfolio(doc, id.slice(10));
        }
        catch (e) {
            doc.innerHTML = `<p class="state state-error">${esc(e.message)}</p>`;
        }
        return;
    }
    try {
        const a = await rpc('get_assessment', { id });
        const def = a.template.definition;
        const v = a.versions[a.versions.length - 1];
        if (!v) {
            doc.innerHTML = '<p>This evaluation has not been signed yet, so there is nothing to print.</p>';
            return;
        }
        doc.innerHTML = `<p class="watermark">UNOFFICIAL DRAFT — NOT AN OFFICIAL PCP DOCUMENT</p>
      <div class="letterhead"><b>ILOILO DOCTORS’ HOSPITAL, INC.</b>DEPARTMENT OF INTERNAL MEDICINE<br>West Avenue, Molo, Iloilo City</div>
      <p class="muted" style="text-align:right">${esc(def.printed_label ?? '')}</p>
      <h1 style="text-align:center;font-size:1.1rem">PCP OBE-CBTP IN INTERNAL MEDICINE<br>${esc(def.title)}</h1>
      <p><b>NAME:</b> ${esc(a.resident.full_name)} &nbsp; <b>YEARLEVEL:</b> ${['', 'I', 'II', 'III'][a.year_level] ?? '—'} &nbsp; <b>Date:</b> ${fmtDate(a.encounter_date)}
        ${a.rotation ? ` &nbsp; <b>Area of Rotation:</b> ${esc(a.rotation.area)}` : ''} &nbsp; <b>Case code:</b> ${esc(a.encounter_ref ?? '—')}</p>
      ${renderForm(def, v.responses, { editable: false, skill: a.skill_key })}
      ${summary(def, v.responses, v.computed)}
      <h3>Signatures</h3><ul class="plain">${a.signatures.filter((s) => s.version === v.version).map((s) => `<li>${esc(s.kind === 'acknowledgement' ? 'Acknowledged (receipt)' : 'Signed')}: <b>${esc(s.name)}</b> — ${esc(s.role)} — ${fmtDateTime(s.signed_at)}<br><small>${esc(s.statement)}</small></li>`).join('')}</ul>
      <p class="foot">${esc(a.request_code)} · signed version ${v.version}${v.correction_reason ? ` (correction: ${esc(v.correction_reason)})` : ''} · template v${a.template.version}
        (${esc(String(a.template.review_status).replace(/_/g, ' '))}) · source: ${esc(def.source_file)} · printed ${fmtDateTime(new Date().toISOString())} (Asia/Manila).
        Electronic signatures here are records of authenticated sign-off in this system; no claim of legal validity or accreditation is made.</p>
      <p class="noprint"><button class="btn btn-primary" onclick="window.print()">Print</button></p>`;
    }
    catch (e) {
        doc.innerHTML = `<p class="state state-error">${esc(e.message)}</p>`;
    }
}
main();
