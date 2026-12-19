// Alerts on this device: service worker, Web Push subscription, Home Screen badge, and the in-app banner for new notices.
import { rpc } from './api.js';
import { esc } from './dom.js';

export interface PushState { supported: boolean; ios: boolean; standalone: boolean; permission: NotificationPermission | 'unsupported'; needsInstall: boolean }

export function pushState(): PushState {
  const ua = navigator.userAgent;
  const ios = /iPhone|iPad|iPod/.test(ua) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
  const standalone = window.matchMedia?.('(display-mode: standalone)').matches || (navigator as any).standalone === true;
  const supported = window.isSecureContext && 'serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window;
  return { supported, ios, standalone, permission: 'Notification' in window ? Notification.permission : 'unsupported',
    needsInstall: ios && !standalone };   // iPhone/iPad: web push works only from the Home Screen app
}

let reg: Promise<ServiceWorkerRegistration | null> | null = null;
export function registerWorker(): Promise<ServiceWorkerRegistration | null> {
  if (!('serviceWorker' in navigator) || !window.isSecureContext) return Promise.resolve(null);
  reg ??= navigator.serviceWorker.register('./sw.js', { scope: './' }).catch(() => null);
  return reg;
}

function keyBytes(b64url: string): Uint8Array {
  const b64 = b64url.replace(/-/g, '+').replace(/_/g, '/') + '='.repeat((4 - (b64url.length % 4)) % 4);
  return Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
}

export async function currentSubscription(): Promise<PushSubscription | null> {
  const r = await registerWorker();
  try { return (await r?.pushManager.getSubscription()) ?? null; } catch { return null; }
}

export type EnableResult = 'on' | 'denied' | 'unsupported' | 'needs-install' | 'not-configured' | 'failed';

/** Must be called from a tap (browsers only show the permission prompt after a user gesture). */
export async function enablePush(): Promise<EnableResult> {
  const st = pushState();
  if (st.needsInstall) return 'needs-install';
  if (!st.supported) return 'unsupported';
  const cfg = await rpc('push_config');
  if (!cfg.enabled) return 'not-configured';
  const perm = await Notification.requestPermission();
  if (perm !== 'granted') return 'denied';
  const r = await registerWorker();
  if (!r) return 'unsupported';
  try {
    const existing = await r.pushManager.getSubscription();
    const sub = existing ?? await r.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: keyBytes(cfg.public_key) as BufferSource });
    const j = sub.toJSON();
    await rpc('save_push_subscription', { endpoint: j.endpoint, keys: j.keys, user_agent: navigator.userAgent.slice(0, 300) });
    return 'on';
  } catch { return 'failed'; }
}

export async function disablePush() {
  const sub = await currentSubscription();
  if (!sub) return;
  try { await rpc('delete_push_subscription', { endpoint: sub.endpoint }); } catch { /* still unsubscribe locally */ }
  try { await sub.unsubscribe(); } catch { /* ignore */ }
}

/** Number on the Home Screen icon (installed app on iPhone, Android and desktop). */
export function setBadge(n: number) {
  const nav = navigator as any;
  try { if (n > 0) nav.setAppBadge?.(n); else nav.clearAppBadge?.(); } catch { /* unsupported */ }
}

// ---------------------------------------------------------------- in-app banner for a new notice
export function banner(n: { title: string; body?: string | null; link?: string | null }) {
  document.querySelector('.alert-banner')?.remove();
  const el = document.createElement('div');
  el.className = 'alert-banner';
  el.setAttribute('role', 'alert');
  el.innerHTML = `<span class="alert-icon" aria-hidden="true">🔔</span><div class="alert-text"><b>${esc(n.title)}</b>${n.body ? `<small>${esc(n.body)}</small>` : ''}</div>
    ${n.link ? `<a class="btn btn-primary" href="${esc(n.link)}">Open</a>` : ''}<button class="icon-btn" aria-label="Dismiss">✕</button>`;
  const close = () => { el.classList.add('leaving'); window.setTimeout(() => el.remove(), 250); };
  el.querySelector('button')!.addEventListener('click', close);
  el.querySelector('a')?.addEventListener('click', close);
  document.body.append(el);
  try { navigator.vibrate?.(120); } catch { /* unsupported */ }
  window.setTimeout(close, 12000);
}

/** When the app is open in a background tab and this device has no push, show a system notice locally. */
export async function localNotice(n: { id: number; title: string; body?: string | null; link?: string | null }) {
  if (document.visibilityState === 'visible' || !('Notification' in window) || Notification.permission !== 'granted') return;
  if (await currentSubscription()) return;   // the server push will arrive; avoid a duplicate
  const r = await registerWorker();
  try { await r?.showNotification(n.title, { body: n.body ?? '', tag: `n${n.id}`, icon: 'icons/icon-192.png', data: { url: n.link ?? '#/todo' } }); } catch { /* ignore */ }
}
