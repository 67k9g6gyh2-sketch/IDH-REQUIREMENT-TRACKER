// Live updates. A small client for Supabase Realtime (Phoenix channels, JSON protocol 1.0.0) that joins PRIVATE
// Broadcast topics: 'person:<my id>' for everyone and 'dept' for the Training Officer and Training Core. The database
// decides who may join (RLS on realtime.messages). A signal carries no record content — only "something of this kind
// changed" — and the screen then re-reads through the normal, permission-checked API.
// Without a websocket (local dev server, blocked network) screens fall back to re-reading on a timer.
import { currentSession, onSession, realtimeEndpoint } from './api.js';

export type LiveState = 'connecting' | 'live' | 'polling' | 'offline';
export interface Signal { topic: string; kind?: string; resident_id?: string | null }

let sock: WebSocket | null = null;
let state: LiveState = 'polling';
let topics: string[] = [];
let ref = 0;
const joinRef = new Map<string, string>();
const joined = new Set<string>();
let heartbeat: number | undefined;
let retryTimer: number | undefined;
let retries = 0;
let stopped = true;
const stateFns = new Set<(s: LiveState) => void>();
const signalFns = new Set<(s: Signal) => void>();

export const liveState = () => state;
export function onLiveState(f: (s: LiveState) => void) { stateFns.add(f); return () => { stateFns.delete(f); }; }
export function onSignal(f: (s: Signal) => void) { signalFns.add(f); return () => { signalFns.delete(f); }; }
function setState(s: LiveState) { if (s !== state) { state = s; stateFns.forEach((f) => f(s)); } }

function send(topic: string, event: string, payload: unknown, r: string | null = String(++ref), jr: string | null = null) {
  if (sock?.readyState === WebSocket.OPEN) sock.send(JSON.stringify({ topic, event, payload, ref: r, join_ref: jr }));
}

function join(topic: string) {
  const r = String(++ref);
  joinRef.set(topic, r);
  send(`realtime:${topic}`, 'phx_join', {
    config: { broadcast: { ack: false, self: false }, presence: { key: '', enabled: false }, postgres_changes: [], private: true },
    access_token: currentSession()?.access_token,
  }, r, r);
}

function refreshState() {
  if (stopped || !sock || sock.readyState !== WebSocket.OPEN) return;
  setState(topics.length && topics.every((t) => joined.has(t)) ? 'live' : 'connecting');
}

function handle(m: any) {
  const topic = String(m.topic ?? '').replace(/^realtime:/, '');
  if (m.event === 'phx_reply' && joinRef.get(topic) === m.ref) {
    if (m.payload?.status === 'ok') { joined.add(topic); refreshState(); }
    else { joined.delete(topic); setState('polling'); console.warn('live: could not join', topic, m.payload?.response); }
    return;
  }
  if (m.event === 'broadcast') {
    const p = m.payload?.payload ?? {};
    signalFns.forEach((f) => f({ topic, kind: p.kind, resident_id: p.resident_id ?? null }));
    return;
  }
  if ((m.event === 'phx_error' || m.event === 'phx_close') && topics.includes(topic)) {
    joined.delete(topic); refreshState();
    window.setTimeout(() => { if (!stopped && topics.includes(topic) && !joined.has(topic)) join(topic); }, 2000);
    return;
  }
  if (m.event === 'system' && m.payload?.status === 'error') console.warn('live:', m.payload?.message);
}

function connect() {
  const url = realtimeEndpoint();
  if (!url || typeof WebSocket === 'undefined') { setState('polling'); return; }
  window.clearTimeout(retryTimer);
  setState('connecting');
  let s: WebSocket;
  try { s = new WebSocket(url); } catch { setState('polling'); schedule(); return; }
  sock = s;
  s.onopen = () => {
    retries = 0; joined.clear();
    topics.forEach(join);
    window.clearInterval(heartbeat);
    heartbeat = window.setInterval(() => send('phoenix', 'heartbeat', {}), 25000);
  };
  s.onmessage = (e) => { try { handle(JSON.parse(e.data)); } catch { /* ignore malformed frames */ } };
  s.onclose = () => {
    if (sock !== s) return;
    window.clearInterval(heartbeat); joined.clear(); sock = null;
    if (stopped) return;
    setState(navigator.onLine === false ? 'offline' : 'polling');
    schedule();
  };
  s.onerror = () => { /* onclose follows */ };
}

function schedule() {
  if (stopped) return;
  window.clearTimeout(retryTimer);
  const wait = [1000, 2000, 5000, 10000, 30000][Math.min(retries++, 4)];
  retryTimer = window.setTimeout(connect, wait);
}

/** Join these topics (replacing any others). Safe to call repeatedly. */
export function startLive(want: string[]) {
  stopped = false;
  const changed = want.join('|') !== topics.join('|');
  const old = topics; topics = [...want];
  if (sock && sock.readyState <= WebSocket.OPEN) {
    if (changed && sock.readyState === WebSocket.OPEN) {
      old.filter((t) => !topics.includes(t)).forEach((t) => { send(`realtime:${t}`, 'phx_leave', {}); joined.delete(t); });
      topics.filter((t) => !joined.has(t)).forEach(join);
      refreshState();
    }
    return;
  }
  connect();
}

export function stopLive() {
  stopped = true; topics = []; joined.clear();
  window.clearInterval(heartbeat); window.clearTimeout(retryTimer);
  const s = sock; sock = null;
  try { s?.close(); } catch { /* ignore */ }
  setState('polling');
}

/** Reconnect now if the connection dropped (e.g. the phone woke up). */
export function nudgeLive() { if (!stopped && !sock) { retries = 0; connect(); } }

// A refreshed sign-in token is handed to every joined channel so authorization stays current.
onSession((s) => {
  if (!s) { stopLive(); return; }
  joined.forEach((t) => send(`realtime:${t}`, 'access_token', { access_token: s.access_token }));
  // a channel refused or closed for an expired token gets a fresh try with the new one
  if (!stopped && sock?.readyState === WebSocket.OPEN) topics.filter((t) => !joined.has(t)).forEach(join);
});
window.addEventListener('online', () => nudgeLive());
