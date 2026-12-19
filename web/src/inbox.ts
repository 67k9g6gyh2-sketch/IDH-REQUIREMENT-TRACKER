// To do list, notification inbox, bell count, Home Screen badge and alert settings.
import { rpc } from './api.js';
import { esc, fmtDate, fmtDateTime, sheet, empty, toast, badge } from './dom.js';
import { pushState, enablePush, disablePush, currentSubscription, setBadge, banner, localNotice, type EnableResult } from './notify.js';
import type { Ctx } from './app.js';

export interface Action { kind: string; role: string; title: string; detail: string; link: string; since: string; due_on: string | null; urgency: string }

let lastSeen = Number(localStorage.getItem('idh-last-notice') || 0);
let primed = false;
let latest: { count: number; unread: number; items: Action[] } = { count: 0, unread: 0, items: [] };
export const latestActions = () => latest;

const URGENCY: Record<string, [string, 'bad' | 'warn' | 'info' | 'neutral']> = {
  overdue: ['Overdue', 'bad'], soon: ['Due soon', 'warn'], waiting: ['Waiting 3+ days', 'warn'], normal: ['', 'neutral'],
};

const VERB: Record<string, string> = { respond: 'Respond', finish: 'Continue', release: 'Release', review: 'Review', certify: 'Certify',
  signoff: 'Sign', survey: 'Answer', acknowledge: 'Acknowledge feedback', correct: 'Correct', reselect: 'Ask again', revise: 'Open',
  read_review: 'Read', reassign: 'Reassign' };
const verb = (a: Action) => a.kind === 'due' ? (a.title.startsWith('Write') ? 'Write it' : 'Request') : VERB[a.kind] ?? 'Open';

function since(at: string): string {
  const d = Math.floor((Date.now() - new Date(at).getTime()) / 86400000);
  return d <= 0 ? 'today' : d === 1 ? 'since yesterday' : `${d} days`;
}

export function todoList(items: Action[], limit = 0): string {
  const list = limit ? items.slice(0, limit) : items;
  return `<ul class="rows todo">${list.map((a) => {
    const [u, tone] = URGENCY[a.urgency] ?? URGENCY.normal;
    return `<li class="row todo-${esc(a.urgency)}"><div class="row-main"><div class="row-title">${esc(a.title)}</div>
      <div class="row-meta">${u ? badge(u, tone) + ' ' : ''}${esc(a.detail)}${a.since ? ` · <span class="muted">${esc(since(a.since))}</span>` : ''}</div></div>
      <div class="row-action"><a class="btn ${a.urgency === 'overdue' || a.urgency === 'soon' ? 'btn-primary' : ''}" href="${esc(a.link)}" data-close>${esc(verb(a))}</a></div></li>`;
  }).join('')}</ul>`;
}

/** "To do" card for the top of a home screen. Empty when nothing is waiting. */
export function todoCard(items: Action[], title = 'To do'): string {
  if (!items.length) return '';
  return `<section class="card todo-card"><div class="title-row"><h3>${esc(title)} <span class="count">${items.length}</span></h3>
    ${items.length > 5 ? '<a class="link" href="#/todo">See all</a>' : ''}</div>${todoList(items, 5)}</section>`;
}

function paintBell() {
  const b = document.querySelector('.topbar .count-badge') as HTMLElement | null;
  const dot = document.querySelector('.topbar .dot') as HTMLElement | null;
  if (b) { b.hidden = latest.count === 0; b.textContent = latest.count > 99 ? '99+' : String(latest.count); }
  if (dot) dot.hidden = !(latest.count === 0 && latest.unread > 0);
  const bell = document.querySelector('.topbar [data-act="notifications"]');
  bell?.setAttribute('aria-label', `To do: ${latest.count}. Unread notices: ${latest.unread}.`);
  setBadge(latest.count);
}

/** Re-read the to-do count and notices; announce anything new since last time. */
export async function refreshInbox(announce = true) {
  try {
    const [a, notes] = await Promise.all([rpc('my_actions'), rpc<any[]>('my_notifications')]);
    latest = a;
    paintBell();
    const fresh = notes.filter((n) => n.id > lastSeen && !n.read && !n.resolved);
    const maxId = notes.reduce((m, n) => Math.max(m, n.id), lastSeen);
    if (primed && announce && fresh.length) {
      const n = fresh[0];
      banner(fresh.length > 1 ? { title: `${fresh.length} new notices`, body: n.title, link: '#/todo' } : n);
      void localNotice(n);
    }
    primed = true;
    if (maxId > lastSeen) { lastSeen = maxId; try { localStorage.setItem('idh-last-notice', String(lastSeen)); } catch { /* ignore */ } }
  } catch { /* offline: next tick retries */ }
}

export function resetInbox() { primed = false; latest = { count: 0, unread: 0, items: [] }; setBadge(0); }

// ---------------------------------------------------------------- alert settings
function resultText(r: EnableResult): string {
  return {
    on: 'Alerts are on for this device.',
    denied: 'Alerts are blocked for this site. Allow notifications for it in your browser or phone settings, then try again.',
    unsupported: 'This browser cannot receive alerts. On Android use Chrome; on iPhone add the app to your Home Screen first.',
    'needs-install': 'On iPhone, alerts work from the Home Screen app: tap Share, then “Add to Home Screen”, open the app from that icon and turn alerts on there.',
    'not-configured': 'Alerts are not set up on the server yet.',
    failed: 'Could not turn alerts on. Check your connection and try again.',
  }[r];
}

export async function alertSettingsHtml(): Promise<string> {
  const st = pushState();
  const sub = st.supported ? await currentSubscription() : null;
  const on = !!sub && st.permission === 'granted';
  return `<section class="card alert-settings"><h3>Alerts on this device</h3>
    ${st.needsInstall ? `<p class="hint">${esc(resultText('needs-install'))}</p>`
      : !st.supported ? `<p class="hint">${esc(resultText('unsupported'))}</p>`
      : `<p>${on ? badge('On', 'ok') + ' You get evaluation requests, feedback and reminders here, even when the app is closed (quiet hours 21:00–07:00).'
                 : st.permission === 'denied' ? badge('Blocked', 'bad') + ' ' + esc(resultText('denied'))
                 : badge('Off', 'neutral') + ' Turn on to get requests, feedback and reminders as phone notifications.'}</p>
         <div class="actions">${on ? '<button class="btn" data-alert="test">Send a test alert</button><button class="btn btn-ghost" data-alert="off">Turn off</button>'
                               : st.permission !== 'denied' ? '<button class="btn btn-primary" data-alert="on">Turn on alerts</button>' : ''}</div>`}
    <p class="hint">Alerts show only who and what (for example “Dr. Ana Dela Cruz requests a Mini-CEX”) — never scores, feedback or patient details.</p></section>`;
}

export function bindAlertSettings(root: HTMLElement, rerender: () => void) {
  root.querySelector('[data-alert="on"]')?.addEventListener('click', async () => {
    const r = await enablePush(); toast(resultText(r), r === 'on' ? 'ok' : 'error'); rerender();
  });
  root.querySelector('[data-alert="off"]')?.addEventListener('click', async () => { await disablePush(); toast('Alerts are off for this device.'); rerender(); });
  root.querySelector('[data-alert="test"]')?.addEventListener('click', async () => {
    try { await rpc('push_test'); toast('Test alert sent — it should arrive within a minute.'); } catch (x) { toast((x as Error).message, 'error'); }
  });
}

// ---------------------------------------------------------------- the inbox (bell) and the To do page
function noticesHtml(notes: any[]): string {
  return notes.length ? `<ul class="rows notices">${notes.map((n) => `<li class="row ${n.read || n.resolved ? '' : 'unread'}"><div class="row-main">
      <div class="row-title">${esc(n.title)}${n.resolved ? ` ${badge('Done', 'ok')}` : ''}</div>
      <div class="row-meta">${n.body ? esc(n.body) + ' · ' : ''}${fmtDateTime(n.created_at)}</div></div>
      ${n.link ? `<div class="row-action"><a class="btn btn-ghost" href="${esc(n.link)}" data-close>Open</a></div>` : ''}</li>`).join('')}</ul>`
    : empty('No notifications yet.');
}

export async function openInbox() {
  const [a, notes, settings] = await Promise.all([rpc('my_actions'), rpc<any[]>('my_notifications'), alertSettingsHtml()]);
  latest = a; paintBell();
  await sheet('To do and notifications', `
    <h3 class="section-title">To do <span class="count">${a.count}</span></h3>
    ${a.items.length ? todoList(a.items) : empty('Nothing needs you right now.')}
    <h3 class="section-title">Notifications</h3>${noticesHtml(notes)}${settings}`, (root) => {
    bindAlertSettings(root, () => { document.querySelector('.sheet-wrap')?.remove(); void openInbox(); });
    rpc('mark_notifications_read').then(() => refreshInbox(false)).catch(() => undefined);
  });
}

export async function todoScreen(ctx: Ctx) {
  const [a, notes, settings] = await Promise.all([rpc('my_actions'), rpc<any[]>('my_notifications'), alertSettingsHtml()]);
  latest = a; paintBell();
  ctx.main.innerHTML = `<h2 class="section-title">To do <span class="count">${a.count}</span></h2>
    <p class="hint">Everything waiting for you, most urgent first. It updates by itself and empties as you finish each item.</p>
    ${a.items.length ? todoList(a.items) : empty('Nothing needs you right now.')}
    ${settings}
    <h3 class="section-title">Notifications</h3>${noticesHtml(notes)}`;
  bindAlertSettings(ctx.main, () => todoScreen(ctx));
  ctx.live(() => todoScreen(ctx));
  rpc('mark_notifications_read').catch(() => undefined);
}

// ---------------------------------------------------------------- first-run nudge
export async function nudge() {
  const st = pushState();
  let dismissed = false;
  try { dismissed = localStorage.getItem('idh-alert-nudge') === 'no'; } catch { /* ignore */ }
  if (dismissed || st.permission === 'denied' || document.querySelector('.alert-nudge')) return;
  if (st.supported && !st.needsInstall && (await currentSubscription()) && st.permission === 'granted') return;
  if (!st.supported && !st.needsInstall) return;
  const el = document.createElement('div');
  el.className = 'alert-nudge';
  el.innerHTML = st.needsInstall
    ? `<span>🔔 Get alerts for evaluation requests and reminders: tap <b>Share</b> → <b>Add to Home Screen</b>, then open the app from its icon.</span><button class="link" data-no>Not now</button>`
    : `<span>🔔 Get alerts for evaluation requests and reminders on this device.</span><button class="btn btn-primary" data-yes>Turn on</button><button class="link" data-no>Not now</button>`;
  el.querySelector('[data-no]')!.addEventListener('click', () => { try { localStorage.setItem('idh-alert-nudge', 'no'); } catch { /* ignore */ } el.remove(); });
  el.querySelector('[data-yes]')?.addEventListener('click', async () => { const r = await enablePush(); toast(resultText(r), r === 'on' ? 'ok' : 'error'); el.remove(); });
  document.querySelector('nav.tabs')?.after(el);
}

export { fmtDate };
