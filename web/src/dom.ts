// Small DOM helpers: escaping, Manila time formatting, toasts, bottom sheets, loading/error states.

export const esc = (v: unknown): string =>
  String(v ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]!));

export const $ = <T extends Element = HTMLElement>(sel: string, root: ParentNode = document) => root.querySelector(sel) as T | null;
export const $$ = <T extends Element = HTMLElement>(sel: string, root: ParentNode = document) => Array.from(root.querySelectorAll(sel)) as T[];

const TZ = 'Asia/Manila';
export function fmtDate(d?: string | null): string {
  if (!d) return '—';
  const dt = d.length === 10 ? new Date(d + 'T00:00:00+08:00') : new Date(d);
  return dt.toLocaleDateString('en-PH', { timeZone: TZ, day: 'numeric', month: 'short', year: 'numeric' });
}
export function fmtDateTime(d?: string | null): string {
  if (!d) return '—';
  return new Date(d).toLocaleString('en-PH', { timeZone: TZ, day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit' });
}
export function fmtTime(d?: string | Date | null): string {
  if (!d) return '';
  return new Date(d).toLocaleTimeString('en-PH', { timeZone: TZ, hour: 'numeric', minute: '2-digit' });
}
export function todayManila(): string {
  return new Date().toLocaleDateString('en-CA', { timeZone: TZ });
}

export function toast(msg: string, kind: 'ok' | 'error' = 'ok', action?: { label: string; run: () => void }) {
  let box = $('#toasts');
  if (!box) { box = document.createElement('div'); box.id = 'toasts'; box.setAttribute('role', 'status'); box.setAttribute('aria-live', 'polite'); document.body.append(box); }
  const t = document.createElement('div');
  t.className = `toast toast-${kind}`;
  const span = document.createElement('span'); span.textContent = msg; t.append(span);
  if (action) {
    const b = document.createElement('button'); b.className = 'toast-action'; b.textContent = action.label;
    b.addEventListener('click', () => { t.remove(); action.run(); }); t.append(b);
  }
  box.append(t);
  setTimeout(() => t.remove(), kind === 'error' ? 7000 : action ? 6500 : 3500);
}

export function loading(label = 'Loading…') {
  return `<div class="state" role="status"><span class="spinner" aria-hidden="true"></span> ${esc(label)}</div>`;
}
export function empty(label: string) {
  return `<div class="state state-empty">${esc(label)}</div>`;
}
export function errorBox(msg: string) {
  return `<div class="state state-error" role="alert"><p>${esc(msg)}</p><button class="btn" data-act="retry">Try again</button></div>`;
}

// A bottom sheet (phone) / centred dialog (desktop). Resolves when closed.
export function sheet(title: string, bodyHtml: string, onMount?: (root: HTMLElement, close: () => void) => void): Promise<void> {
  return new Promise((resolve) => {
    const wrap = document.createElement('div');
    wrap.className = 'sheet-wrap';
    wrap.innerHTML = `<div class="sheet" role="dialog" aria-modal="true" aria-labelledby="sheet-title">
      <div class="sheet-head"><h2 id="sheet-title">${esc(title)}</h2><button class="icon-btn" data-close aria-label="Close">✕</button></div>
      <div class="sheet-body">${bodyHtml}</div></div>`;
    const close = () => { wrap.remove(); document.removeEventListener('keydown', onKey); resolve(); };
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') close(); };
    wrap.addEventListener('click', (e) => { if (e.target === wrap || (e.target as HTMLElement).closest('[data-close]')) close(); });
    document.addEventListener('keydown', onKey);
    document.body.append(wrap);
    onMount?.(wrap.querySelector('.sheet') as HTMLElement, close);
    (wrap.querySelector('input,select,textarea,button:not([data-close])') as HTMLElement | null)?.focus();
  });
}

export function statusLabel(s: string): string {
  return ({ requested: 'Awaiting evaluator', accepted: 'Accepted', in_progress: 'Being evaluated', draft: 'Draft',
    returned: 'Returned to you', signed: 'Signed — not yet released', released: 'Feedback released', acknowledged: 'Acknowledged',
    declined: 'Declined', cancelled: 'Cancelled', expired: 'Expired', open: 'Open', completed: 'Completed', exempt: 'Exempt' } as Record<string, string>)[s] ?? s;
}

export function actorLabel(a: string): string {
  return ({ evaluator: 'Evaluator acts next', resident: 'You act next', none: 'Done', officer: 'Training Officer acts next',
    department: 'Scheduled by the department' } as Record<string, string>)[a] ?? a;
}

export function badge(text: string, tone: 'neutral' | 'warn' | 'ok' | 'bad' | 'info' = 'neutral') {
  return `<span class="badge badge-${tone}">${esc(text)}</span>`;
}

export function outcomeBadge(o?: string | null) {
  if (!o) return '';
  return ({ meets_mpl: badge('Meets MPL 7', 'ok'), below_mpl: badge('Below MPL 7 — reassess', 'bad'),
    incomplete: badge('Incomplete', 'warn'), not_scored: badge('Not scored', 'neutral') } as Record<string, string>)[o] ?? badge(o);
}
