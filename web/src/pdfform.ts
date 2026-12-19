// Prints a signed record ON the original form: each source PDF page is the background, and the scores, ticks,
// circles, feedback and sign-offs are placed where the paper form has them (positions measured from the PDF by
// scripts/build_print_layouts.py). The browser's "Print → Save as PDF" then gives a filled-in copy of the actual form.
import { esc, fmtDate, fmtDateTime } from './dom.js';

const ROMAN = ['', 'I', 'II', 'III'];
const initials = (n: string) => n.replace(/\(.*?\)/g, '').replace(/^(Dr|Dra)\.?\s+/i, '').split(/\s+/).filter(Boolean).map((w) => w[0].toUpperCase() + '.').join('');
const layouts = new Map<string, any>();

export async function hasLayout(code: string): Promise<boolean> {
  try { await loadLayout(code); return true; } catch { return false; }
}

async function loadLayout(code: string) {
  if (!layouts.has(code)) {
    const r = await fetch(`forms/${code}/layout.json`, { cache: 'force-cache' });
    if (!r.ok) throw new Error('no layout');
    layouts.set(code, await r.json());
  }
  return layouts.get(code);
}

export interface FormData {
  code: string;
  r: any;               // responses: scores, choices, text, agree, evaluation_type, skill, assistance, next_step
  comp?: any;           // computed (signed version)
  meta: Record<string, string>;
  sig: Record<string, string>;
  footer: string;
  skill?: string | null;
  category?: string | null;
  extraPages?: { title: string; body: string }[];
  labels?: Record<string, string>;
  lc?: any;             // learning contract (get_contract)
}

function value(d: FormData, key: string): string {
  const sub = (k: string) => k.replace('DSK.', `${d.skill}.`);
  if (key.startsWith('meta.')) return d.meta[key.slice(5)] ?? '';
  if (key.startsWith('sig:')) return d.sig[key.slice(4)] ?? '';
  if (key.startsWith('score:')) {
    const v = d.r.scores?.[sub(key.slice(6))];
    return v === undefined || v === null ? '' : v === 'NA' ? 'N/A' : String(v);
  }
  if (key.startsWith('comp:')) {
    const c = d.comp?.sections?.[key.slice(5)];
    return !c ? '' : c.complete ? Number(c.score).toFixed(2) : 'Incomplete';
  }
  if (key.startsWith('text:')) {
    const k = sub(key.slice(5));
    let t = d.r.text?.[k] ?? '';
    if (k === 'overall_feedback' && d.r.next_step) t = t ? `${t}\nAgreed next step: ${d.r.next_step}` : `Agreed next step: ${d.r.next_step}`;
    return t;
  }
  if (key.startsWith('lc.') && d.lc) {
    const c = d.lc;
    if (key.startsWith('lc.tally:')) {
      const st = c.rows[key.slice(9)];
      if (!st) return '';
      return [st.reported ? String(st.reported) : '', st.read_only ? 'X' : '', st.no_idea ? '⊗' : ''].filter(Boolean).join(' · ');
    }
    if (key.startsWith('lc.cert:')) {
      const st = c.rows[key.slice(8)];
      if (!st?.certified) return '';
      const who = Array.from(new Set(st.entries.filter((e: any) => e.certified && e.certified_by).map((e: any) => initials(e.certified_by)))).join(', ');
      return `${st.certified} ✓ ${who}`;
    }
    if (key === 'lc.goals') return c.additional_goals ?? '';
    if (key === 'lc.head') return c.signoffs.find((x: any) => x.slot === 3)?.name ?? '';
    if (key.startsWith('lc.date:')) {
      const so = c.signoffs.filter((x: any) => x.stage === key.slice(8));
      return so.length ? fmtDate(so[0].discussed_on) : '';
    }
    if (key.startsWith('lc.sign:')) {
      const [, stage, slot] = key.split(':');
      const so = c.signoffs.find((x: any) => x.stage === stage && String(x.slot) === slot);
      return so ? `${so.name} · ${fmtDate(so.signed_at)}` : '';
    }
  }
  if (key === 'dops.assist') {
    const a = d.r.assistance === 'without_assist' ? 'done without assist' : d.r.assistance === 'with_assist' ? 'done with assist' : '';
    return a ? `Level: ${a}` : '';
  }
  return '';
}

function matches(d: FormData, f: any): boolean {
  if (f.t === 'tick') return f.k === 'type' && d.r.evaluation_type === f.v;
  if (f.k.startsWith('choice:')) return d.r.choices?.[f.k.slice(7)] === f.v;
  if (f.k.startsWith('agree:')) return d.r.agree?.[f.k.slice(6)] === f.v;
  if (f.k === 'skill') return d.skill === f.v;
  if (f.k.startsWith('score:')) return String(d.r.scores?.[f.k.slice(6).replace('DSK.', `${d.skill}.`)]) === f.v;
  return false;
}

const applies = (d: FormData, when: any) => !when || (when.skill ? when.skill === d.skill : true) && (when.category ? when.category === d.category : true);

// Returns the HTML of the filled pages (plus a continuation page for text that does not fit).
export async function renderFilled(d: FormData): Promise<string> {
  const L = await loadLayout(d.code);
  const out: string[] = [];
  L.pages.forEach((pg: any, n: number) => {
    if (!applies(d, pg.when)) return;
    const fields = L.fields.filter((f: any) => f.p === n && applies(d, f.when));
    const items = fields.map((f: any) => {
      const [x0, top, x1, bottom] = f.b;
      const pos = `left:${x0}pt;top:${top}pt;width:${x1 - x0}pt;height:${bottom - top}pt`;
      if (f.t === 'text') {
        const v = value(d, f.k);
        if (!v) return '';
        return `<div class="ff ff-text ${f.al === 'center' ? 'ff-center' : ''} ${f.ml === 1 ? 'ff-one' : ''}" data-key="${esc(f.k)}" style="${pos};font-size:${f.fs}pt">${esc(v)}</div>`;
      }
      if (!matches(d, f)) return '';
      if (f.t === 'circle') return `<div class="ff ff-circle" style="${pos}"></div>`;
      return `<div class="ff ff-check" style="${pos}">✓</div>`;
    }).join('');
    const size = pg.h <= 800 ? 'pg-letter' : pg.h <= 950 ? 'pg-long' : 'pg-legal';
    out.push(`<section class="pg ${size}" style="width:${pg.w}pt;height:${pg.h}pt">
      <img class="pg-bg" src="forms/${esc(d.code)}/${esc(pg.img)}" alt="">${items}<div class="ff-foot">${esc(d.footer)}</div></section>`);
  });
  return out.join('');
}

// After the pages are in the document: shrink text to fit its box; whatever still does not fit goes to a continuation page.
export function fitText(root: HTMLElement, d: FormData): string[] {
  const overflow: string[] = [];
  root.querySelectorAll<HTMLElement>('.ff-text').forEach((el) => {
    let size = parseFloat(el.style.fontSize);
    while ((el.scrollHeight > el.clientHeight + 1 || el.scrollWidth > el.clientWidth + 1) && size > 5) {
      size -= 0.5; el.style.fontSize = `${size}pt`;
    }
    const k0 = el.dataset.key!;
    const freeText = k0.startsWith('text:') || k0 === 'lc.goals';
    if ((el.scrollHeight > el.clientHeight + 1 || el.scrollWidth > el.clientWidth + 1) && !freeText) {
      while ((el.scrollHeight > el.clientHeight + 1 || el.scrollWidth > el.clientWidth + 1) && size > 3.5) { size -= 0.25; el.style.fontSize = `${size}pt`; }
      return;  // scores, counts, names and sign-offs are never cut or moved to an attachment
    }
    if (el.scrollHeight > el.clientHeight + 1 || el.scrollWidth > el.clientWidth + 1) {
      const key = el.dataset.key!;
      if (!overflow.includes(key)) overflow.push(key);
      el.classList.add('ff-cut');
      el.textContent = (el.textContent ?? '').slice(0, Math.max(10, Math.floor((el.textContent ?? '').length * 0.4))) + ' … (continued on the attached page)';
      let s2 = parseFloat(el.style.fontSize);
      while (el.scrollHeight > el.clientHeight + 1 && s2 > 4.5) { s2 -= 0.5; el.style.fontSize = `${s2}pt`; }
    }
  });
  return overflow.map((k) => `<h3>${esc(d.labels?.[k] ?? k.replace(/^text:/, ''))}</h3><p>${esc(value(d, k)).replace(/\n/g, '<br>')}</p>`);
}

export function continuation(d: FormData, blocks: string[]): string {
  const extra = (d.extraPages ?? []).map((p) => `<h3>${esc(p.title)}</h3><p>${esc(p.body).replace(/\n/g, '<br>')}</p>`);
  const all = [...blocks, ...extra];
  if (!all.length) return '';
  return `<section class="pg pg-letter pg-cont" style="width:612pt;min-height:792pt"><div class="cont-body">
    <p class="cont-head">Attachment to ${esc(d.meta.form_title ?? 'the form')} — ${esc(d.meta.resident ?? '')}</p>${all.join('')}</div>
    <div class="ff-foot">${esc(d.footer)}</div></section>`;
}

// ---------------------------------------------------------------- data builders
function labelsFor(def: any): Record<string, string> {
  const m: Record<string, string> = {};
  for (const s of def.sections ?? []) for (const f of s.fields ?? []) m[`text:${s.key}.${f.key}`] = `${s.title} — ${f.label.replace(/:$/, '')}`;
  for (const f of [...(def.fields ?? []), ...(def.narrative ?? [])]) m[`text:${f.key}`] = f.label;
  return m;
}

export function fromAssessment(a: any): FormData | null {
  const v = a.versions[a.versions.length - 1];
  if (!v) return null;
  const def = a.template.definition;
  const skill = v.responses.skill ?? a.skill_key ?? null;
  const evalSig = a.signatures.find((s: any) => s.version === v.version && s.kind === 'attestation');
  const ack = a.signatures.find((s: any) => s.version === v.version && s.kind === 'acknowledgement');
  return {
    code: a.template_code, r: v.responses, comp: v.computed, skill,
    category: def.skills?.find((s: any) => s.key === skill)?.category ?? null,
    meta: { resident: a.resident.full_name, year_level: ROMAN[a.year_level] ?? '', date: fmtDate(a.encounter_date),
            area: a.rotation?.area ?? '', form_title: def.title },
    sig: { evaluator: evalSig ? `${evalSig.name} · e-signed ${fmtDate(evalSig.signed_at)}` : '',
           evaluator_short: evalSig ? `${evalSig.name}, ${fmtDate(evalSig.signed_at)}` : '',
           initials: evalSig ? `${initials(evalSig.name)}\n${new Date(evalSig.signed_at).toLocaleDateString('en-PH', { timeZone: 'Asia/Manila', month: 'numeric', day: 'numeric', year: '2-digit' })}` : '',
           resident: ack ? `${ack.name} · acknowledged ${fmtDate(ack.signed_at)}` : '' },
    footer: `${a.request_code} · signed version ${v.version}${v.correction_reason ? ' (corrected)' : ''} · ${fmtDateTime(v.signed_at)} · e-sign-offs recorded in IDH IM Residency Portfolio · unofficial copy`,
    labels: labelsFor(def),
  };
}

export function fromSubmission(s: any, def: any, yl?: number | null): FormData {
  const content = s.content ?? {}, review = s.review ?? {};
  return {
    code: s.template_code,
    r: { scores: content.scores ?? {}, choices: review.choices ?? {}, text: { ...(content.text ?? {}), ...(review.text ?? {}) } },
    meta: { resident: s.resident, year_level: ROMAN[yl ?? 0] ?? '', date: fmtDate(s.reviewed_at ?? s.submitted_at), form_title: def.title },
    sig: { resident: s.submitted_at ? `${s.resident} · submitted ${fmtDate(s.submitted_at)}` : '',
           evaluator: s.reviewed_at ? `${s.reviewer} · e-signed ${fmtDate(s.reviewed_at)}` : '',
           reviewer: s.reviewed_at ? `${s.reviewer} · e-signed ${fmtDate(s.reviewed_at)}` : '' },
    footer: `${def.printed_label ?? ''} · reviewed ${fmtDateTime(s.reviewed_at)} · e-sign-offs recorded in IDH IM Residency Portfolio · unofficial copy`,
    extraPages: s.template_code === 'F11-REFLECT' ? [{ title: `Reflection paper: ${content.title ?? ''}`, body: content.paper ?? '' }] : [],
    labels: labelsFor(def),
  };
}

export function fromContract(c: any, yl?: number | null): FormData {
  const certified = Object.values(c.rows as Record<string, any>).reduce((n: number, r: any) => n + r.certified, 0);
  return {
    code: c.template_code, r: {}, lc: c,
    meta: { resident: c.resident, year_level: ROMAN[yl ?? 0] ?? '', date: fmtDate(new Date().toISOString()),
            inclusive: `${fmtDate(c.rotation.starts_on)} – ${fmtDate(c.rotation.ends_on)}`, form_title: c.title },
    sig: {},
    footer: `${c.title} · ${certified} certified case(s) · (#) actual count · X read only · ⊗ no idea · blank = unrecorded · printed from IDH IM Residency Portfolio · unofficial copy`,
  };
}
