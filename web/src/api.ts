// Supabase REST client without dependencies: GoTrue (auth) and PostgREST RPC.
// The anon key is public by design; every rule is enforced in the database for the signed-in user.

declare global {
  interface Window { PORTFOLIO_CONFIG?: { supabaseUrl: string; anonKey: string; demo?: boolean; realtime?: boolean } }
}

const cfg = window.PORTFOLIO_CONFIG ?? { supabaseUrl: location.origin, anonKey: 'local-dev' };
const BASE = cfg.supabaseUrl.replace(/\/$/, '');
const KEY = 'idh-portfolio-session';

export interface Session { access_token: string; refresh_token: string; expires_at: number; user: { id: string; email: string } }

export class ApiError extends Error {
  constructor(public status: number, message: string, public code?: string) { super(message); }
  get conflict() { return this.status === 409; }
  get offline() { return this.status === 0; }
}

let session: Session | null = load();
const listeners = new Set<(s: Session | null) => void>();

function load(): Session | null {
  try { return JSON.parse(localStorage.getItem(KEY) || 'null'); } catch { return null; }
}
function store(s: Session | null) {
  session = s;
  try { s ? localStorage.setItem(KEY, JSON.stringify(s)) : localStorage.removeItem(KEY); } catch { /* private mode */ }
  listeners.forEach((f) => f(s));
}
export function onSession(f: (s: Session | null) => void) { listeners.add(f); }
export function currentSession() { return session; }
export const isDemo = () => cfg.demo !== false;
/** Where the Realtime websocket lives, or null when this backend has none (the local dev server). */
export function realtimeEndpoint(): string | null {
  if (cfg.realtime === false || cfg.anonKey === 'local-dev') return null;
  return `${BASE.replace(/^http/, 'ws')}/realtime/v1/websocket?apikey=${encodeURIComponent(cfg.anonKey)}&vsn=1.0.0`;
}

async function http(path: string, init: RequestInit & { auth?: boolean } = {}): Promise<Response> {
  const headers: Record<string, string> = { 'Content-Type': 'application/json', apikey: cfg.anonKey };
  if (init.auth !== false && session) headers.Authorization = `Bearer ${session.access_token}`;
  try {
    return await fetch(BASE + path, { ...init, headers: { ...headers, ...(init.headers as Record<string, string> || {}) } });
  } catch {
    throw new ApiError(0, 'No connection. Your entry is kept on this screen; try again when you are back online.');
  }
}

/** Is the database behind this site set up? A missing API function (PostgREST 404) means the migrations never ran. */
export async function backendStatus(): Promise<'ready' | 'not_deployed' | 'unreachable'> {
  try {
    const r = await fetch(BASE + '/rest/v1/rpc/app_status', { method: 'POST', headers: { 'Content-Type': 'application/json', apikey: cfg.anonKey }, body: JSON.stringify({ p: {} }) });
    if (r.status !== 404) return 'ready';
    let body: any = {};
    try { body = await r.json(); } catch { /* not json */ }
    return body.code === 'PGRST202' || /could not find the function/i.test(body.message || '') ? 'not_deployed' : 'ready';
  } catch { return 'unreachable'; }
}

async function readError(r: Response): Promise<ApiError> {
  let body: any = {};
  try { body = await r.json(); } catch { /* not json */ }
  const msg = body.message || body.msg || body.error_description || body.error || `Request failed (${r.status})`;
  return new ApiError(r.status, msg, body.code);
}

export async function signIn(email: string, password: string) {
  const r = await http('/auth/v1/token?grant_type=password', { method: 'POST', auth: false, body: JSON.stringify({ email, password }) });
  if (!r.ok) {
    const e = await readError(r);
    throw new ApiError(r.status, r.status === 400 ? 'Email or password is not correct.' : e.message);
  }
  store(withExpiry(await r.json()));
}

function withExpiry(s: any): Session {
  return { ...s, expires_at: s.expires_at ?? Math.floor(Date.now() / 1000) + (s.expires_in ?? 3600) };
}

// One refresh at a time: parallel calls share it (refresh tokens rotate, so a second refresh would race the first).
let refreshing: Promise<boolean> | null = null;
function refresh(): Promise<boolean> {
  refreshing ??= (async () => {
    if (!session?.refresh_token) return false;
    const r = await http('/auth/v1/token?grant_type=refresh_token', { method: 'POST', auth: false, body: JSON.stringify({ refresh_token: session.refresh_token }) });
    if (!r.ok) { store(null); return false; }
    store(withExpiry(await r.json()));
    return true;
  })().finally(() => { refreshing = null; });
  return refreshing;
}

/** Renew the sign-in shortly before it expires, so live channels never sit on an expired token. */
export async function keepFresh(marginSeconds = 120) {
  if (!session || session.expires_at - marginSeconds > Date.now() / 1000) return;
  await refresh();
}

export async function signOut() {
  try { if (session) await http('/auth/v1/logout', { method: 'POST' }); } finally {
    store(null);
    try { Object.keys(localStorage).filter((k) => k.startsWith('idh-unsaved:')).forEach((k) => localStorage.removeItem(k)); } catch { /* ignore */ }
  }
}

export async function requestPasswordReset(email: string) {
  const redirect = location.origin + location.pathname + '#/set-password';
  const r = await http('/auth/v1/recover', { method: 'POST', auth: false, body: JSON.stringify({ email, redirect_to: redirect }) });
  if (!r.ok && r.status !== 429) throw await readError(r);
}

// Invite and recovery links arrive as #access_token=...&refresh_token=...&type=invite|recovery
export function takeSessionFromUrl(): string | null {
  const h = location.hash.replace(/^#\/?/, '');
  if (!h.includes('access_token=')) return null;
  const p = new URLSearchParams(h.slice(h.indexOf('access_token=')));
  const at = p.get('access_token');
  if (!at) return null;
  store({ access_token: at, refresh_token: p.get('refresh_token') || '', expires_at: Math.floor(Date.now() / 1000) + Number(p.get('expires_in') || 3600),
          user: { id: '', email: '' } });
  history.replaceState(null, '', location.pathname + '#/set-password');
  return p.get('type');
}

export async function setPassword(password: string) {
  const r = await http('/auth/v1/user', { method: 'PUT', body: JSON.stringify({ password }) });
  if (!r.ok) throw await readError(r);
}

export async function rpc<T = any>(fn: string, args: Record<string, unknown> = {}): Promise<T> {
  if (session && session.expires_at - 30 < Date.now() / 1000) await refresh();
  // Every API function takes one named jsonb parameter `p`; PostgREST maps the body key to it.
  const body = JSON.stringify({ p: args });
  let r = await http(`/rest/v1/rpc/${fn}`, { method: 'POST', body });
  if (r.status === 401 && session && (await refresh())) {
    r = await http(`/rest/v1/rpc/${fn}`, { method: 'POST', body });
  }
  if (r.status === 401) { store(null); throw new ApiError(401, 'Your session ended. Please sign in again.'); }
  if (!r.ok) throw await readError(r);
  const text = await r.text();
  return (text ? JSON.parse(text) : null) as T;
}

export function newToken(): string {
  return crypto.randomUUID ? crypto.randomUUID() :
    'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, (c) => {
      const r = (crypto.getRandomValues(new Uint8Array(1))[0] & 15);
      return (c === 'x' ? r : (r & 3) | 8).toString(16);
    });
}

// Edge Functions (hosted only): privileged actions such as sending invitations run there, never in the browser.
export async function invoke<T = any>(name: string, body: Record<string, unknown>): Promise<T> {
  if (session && session.expires_at - 30 < Date.now() / 1000) await refresh();
  const r = await http(`/functions/v1/${name}`, { method: 'POST', body: JSON.stringify(body) });
  if (!r.ok) throw await readError(r);
  return (await r.json()) as T;
}
