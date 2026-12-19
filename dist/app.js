// Boot, routing, the app shell with the workspace (role) switcher, and the sign-in screens.
import { rpc, signIn, signOut, currentSession, onSession, requestPasswordReset, takeSessionFromUrl, setPassword, isDemo, ApiError, backendStatus, keepFresh } from './api.js';
import { esc, $, toast, loading, errorBox } from './dom.js';
import * as resident from './resident.js';
import * as evaluator from './evaluator.js';
import * as officer from './officer.js';
import * as admin from './admin.js';
import * as modules from './modules.js';
import { startLive, stopLive, onSignal, liveState, nudgeLive } from './live.js';
import * as inbox from './inbox.js';
import { registerWorker } from './notify.js';
const WS_LABEL = { resident: 'Resident', evaluator: 'Consultant / Evaluator', core: 'Training Core Faculty',
    officer: 'Training Officer', admin: 'Account administration' };
const NAV = {
    resident: [['#/r/today', 'Today'], ['#/r/requirements', 'My Requirements'], ['#/r/log', 'Log Activity'], ['#/r/evaluations', 'Evaluations'], ['#/r/portfolio', 'Portfolio']],
    evaluator: [['#/e/queue', 'Queue'], ['#/e/now', 'Evaluate now'], ['#/survey', 'Surveys']],
    core: [['#/e/queue', 'My evaluations'], ['#/c/mentees', 'My residents'], ['#/e/now', 'Evaluate now'], ['#/msf', 'MSF'], ['#/survey', 'Surveys']],
    officer: [['#/e/queue', 'My evaluations'], ['#/o/dept', 'Department'], ['#/msf', 'MSF'], ['#/o/config', 'Configuration'], ['#/o/reports', 'Reports'], ['#/survey', 'Surveys']],
    admin: [['#/a/people', 'People & roles']],
};
const HOME = { resident: '#/r/today', evaluator: '#/e/queue', core: '#/e/queue', officer: '#/o/dept', admin: '#/a/people' };
function workspacesFor(me) {
    const roles = new Set((me.roles ?? []).map((r) => r.role));
    const w = [];
    if (roles.has('training_officer') || roles.has('assistant_training_officer'))
        w.push('officer');
    if (roles.has('training_core'))
        w.push('core');
    if (['consultant', 'section_head', 'chair'].some((r) => roles.has(r)))
        w.push('evaluator');
    if (roles.has('resident'))
        w.push('resident');
    if (roles.has('account_admin'))
        w.push('admin');
    return w;
}
// A deep link (e.g. from a notification) opens in the workspace it belongs to, if the person holds that role.
function workspaceForPath(path, list) {
    const p = path.split('/')[1];
    const want = p === 'r' ? ['resident'] : p === 'o' ? ['officer'] : p === 'c' ? ['core'] : p === 'a' ? ['admin']
        : p === 'e' || p === 'evaluate' ? ['evaluator', 'core', 'officer'] : [];
    if (!want.length || want.includes(ws))
        return null;
    return want.find((w) => list.includes(w)) ?? null;
}
function scopeText(me, ws) {
    const r = (me.roles ?? []);
    if (ws === 'resident')
        return me.resident ? `YL ${['', 'I', 'II', 'III'][me.resident.year_level] ?? '?'}${me.resident.section ? ' · ' + me.resident.section : ''}` : '';
    if (ws === 'officer') {
        const to = r.find((x) => x.role === 'training_officer');
        const ato = r.find((x) => x.role === 'assistant_training_officer');
        return to ? 'Whole department' : ato ? `Delegated: ${ato.section ?? 'whole department'}` : '';
    }
    if (ws === 'core')
        return 'Assigned residents only';
    if (ws === 'evaluator')
        return 'Assigned residents, rotations and forms';
    return 'Accounts and roles only — no access to evaluations';
}
let me = null;
let ws = 'resident';
function shell() {
    const app = $('#app');
    const list = workspacesFor(me);
    const nav = NAV[ws];
    app.innerHTML = `
  <header class="topbar">
    <a class="brand" href="${HOME[ws]}"><span class="logo" aria-hidden="true">IM</span><span><b>IDH IM Residency Portfolio</b><small>Iloilo Doctors’ Hospital · Department of Internal Medicine</small></span></a>
    <div class="who">
      <button class="role-btn" data-act="switch" aria-haspopup="true" ${list.length < 2 ? 'disabled' : ''}>
        <span class="role-name">${esc(WS_LABEL[ws])}</span><span class="role-scope">${esc(scopeText(me, ws))}</span>${list.length > 1 ? '<span aria-hidden="true">▾</span>' : ''}</button>
      <button class="icon-btn bell" data-act="notifications" aria-label="To do and notifications"><span aria-hidden="true">🔔</span><span class="count-badge" hidden></span><span class="dot" hidden></span></button>
      <button class="link" data-act="signout">Sign out</button>
    </div>
  </header>
  ${isDemo() ? '<div class="demo-banner" role="note">DEMO — fictional records only. Not an official PCP document. Production data is disabled pending departmental privacy and access review.</div>' : ''}
  <nav class="tabs" aria-label="Sections">${nav.map(([h, l]) => `<a href="${h}" data-nav="${h}">${esc(l)}</a>`).join('')}</nav>
  <main id="main" tabindex="-1"></main>`;
    app.querySelector('[data-act="signout"]').addEventListener('click', async () => { stopLive(); inbox.resetInbox(); document.querySelector('#toasts')?.replaceChildren(); await signOut(); location.hash = '#/login'; });
    const bar = app.querySelector('.topbar');
    const setH = () => document.documentElement.style.setProperty('--topbar-h', `${bar.offsetHeight}px`);
    setH();
    if ('ResizeObserver' in window)
        new ResizeObserver(setH).observe(bar);
    app.querySelector('[data-act="switch"]').addEventListener('click', () => switchWorkspace(list));
    app.querySelector('[data-act="notifications"]').addEventListener('click', () => { void inbox.openInbox(); });
    return $('#main');
}
function switchWorkspace(list) {
    const menu = document.createElement('div');
    menu.className = 'sheet-wrap';
    menu.innerHTML = `<div class="sheet" role="dialog" aria-label="Switch workspace"><div class="sheet-head"><h2>Switch workspace</h2><button class="icon-btn" data-close aria-label="Close">✕</button></div>
    <div class="sheet-body">${list.map((w) => `<button class="list-btn ${w === ws ? 'current' : ''}" data-ws="${w}"><b>${esc(WS_LABEL[w])}</b><small>${esc(scopeText(me, w))}</small></button>`).join('')}</div></div>`;
    menu.addEventListener('click', (e) => {
        const b = e.target.closest('[data-ws]');
        if (b) {
            ws = b.dataset.ws;
            try {
                localStorage.setItem('idh-ws', ws);
            }
            catch { /* ignore */ }
            menu.remove();
            location.hash = HOME[ws];
            route(true);
        }
        else if (e.target === menu || e.target.closest('[data-close]'))
            menu.remove();
    });
    document.body.append(menu);
}
async function loadMe() {
    try {
        me = await rpc('whoami');
        const list = workspacesFor(me);
        if (!list.length) {
            $('#app').innerHTML = `<main class="center-card"><h1>No role assigned yet</h1><p>Your account is active but no role has been approved for it. Ask the Training Officer or account administrator.</p><button class="btn" id="so">Sign out</button></main>`;
            $('#so').addEventListener('click', async () => { await signOut(); location.hash = '#/login'; });
            return false;
        }
        const saved = localStorage.getItem('idh-ws') || list[0];
        ws = list.includes(saved) ? saved : list[0];
        const roles = new Set((me.roles ?? []).map((r) => r.role));
        const watchDept = ['training_officer', 'assistant_training_officer', 'training_core'].some((r) => roles.has(r));
        if (me.person?.id)
            startLive([`person:${me.person.id}`, ...(watchDept ? ['dept'] : [])]);
        void registerWorker();
        window.setTimeout(() => { void inbox.nudge(); }, 1500);
        return true;
    }
    catch (e) {
        if (e instanceof ApiError && e.status === 401) {
            location.hash = '#/login';
            return false;
        }
        $('#app').innerHTML = `<main class="center-card">${errorBox(e.message)}</main>`;
        $('#app [data-act="retry"]')?.addEventListener('click', () => boot());
        return false;
    }
}
let shellWs = null;
let navSeq = 0;
let mainEl = null;
async function route(forceShell = false) {
    let hash = location.hash || '#/';
    if (currentSession() && (hash === '#/' || hash === '#' || hash === '') && me) {
        hash = HOME[ws];
        history.replaceState(null, '', location.pathname + hash);
    }
    const [path, query] = hash.slice(1).split('?');
    if (path === '/login')
        return loginScreen();
    if (path === '/set-password')
        return setPasswordScreen();
    if (!currentSession()) {
        location.hash = '#/login';
        return;
    }
    if (!me && !(await loadMe()))
        return;
    const better = workspaceForPath(path, workspacesFor(me));
    if (better) {
        ws = better;
        try {
            localStorage.setItem('idh-ws', ws);
        }
        catch { /* ignore */ }
    }
    if (forceShell || shellWs !== ws || !mainEl || !document.body.contains(mainEl)) {
        mainEl = shell();
        shellWs = ws;
    }
    document.querySelectorAll('.tabs a').forEach((a) => a.classList.toggle('active', hash.startsWith(a.dataset.nav)));
    // Each navigation renders into its own container; a slower, older navigation can never overwrite a newer one.
    const nav = ++navSeq;
    const view = document.createElement('div');
    view.className = 'view';
    viewRefresh = null;
    const ctx = { me, ws, workspaces: workspacesFor(me), route: path, params: new URLSearchParams(query ?? ''), main: view,
        go: (h) => { if (location.hash === h)
            route();
        else
            location.hash = h; }, refreshShell: () => route(true),
        live: (fn) => { if (nav === navSeq) {
            viewRefresh = fn;
            lastRefresh = Date.now();
        } } };
    mainEl.innerHTML = loading();
    const show = () => { if (nav === navSeq && mainEl && !mainEl.contains(view))
        mainEl.replaceChildren(view); };
    try {
        let seg = path.split('/').filter(Boolean);
        if (!seg.length) {
            history.replaceState(null, '', location.pathname + HOME[ws]);
            seg = HOME[ws].slice(2).split('/');
        }
        if (seg[0] === 'r')
            await resident.screen(ctx, seg[1] ?? 'today');
        else if (seg[0] === 'item')
            await resident.item(ctx, seg[1]);
        else if (seg[0] === 'e')
            await evaluator.screen(ctx, seg[1] ?? 'queue');
        else if (seg[0] === 'evaluate')
            await evaluator.evaluate(ctx, seg[1]);
        else if (seg[0] === 'c')
            await officer.mentees(ctx);
        else if (seg[0] === 'o')
            await officer.screen(ctx, seg[1] ?? 'dept');
        else if (seg[0] === 'a')
            await admin.screen(ctx, seg[1] ?? 'people');
        else if (seg[0] === 'review')
            await modules.reviewScreen(ctx, seg[1]);
        else if (seg[0] === 'contract')
            await modules.contractScreen(ctx, seg[1]);
        else if (seg[0] === 'dops')
            await modules.dopsScreen(ctx);
        else if (seg[0] === 'survey')
            await modules.surveyScreen(ctx);
        else if (seg[0] === 'msf')
            await modules.msfScreen(ctx, seg[1]);
        else if (seg[0] === 'todo')
            await inbox.todoScreen(ctx);
        else
            location.hash = HOME[ws];
        show();
        // Lists re-read themselves on live signals; screens with their own live logic registered it already.
        if (nav === navSeq && !viewRefresh) {
            const t = seg[1] ?? '';
            if (seg[0] === 'r' && ['today', 'requirements', 'evaluations', 'portfolio'].includes(t))
                viewRefresh = () => resident.screen(ctx, t);
            else if (seg[0] === 'e' && (t === 'queue' || t === ''))
                viewRefresh = () => evaluator.screen(ctx, 'queue');
            else if (seg[0] === 'item' && seg[1])
                viewRefresh = () => resident.item(ctx, seg[1]);
        }
        if (nav === navSeq)
            mainEl.focus({ preventScroll: true });
    }
    catch (e) {
        if (nav !== navSeq)
            return;
        if (e instanceof ApiError && e.status === 401) {
            me = null;
            location.hash = '#/login';
            return;
        }
        view.innerHTML = errorBox(e.message);
        view.querySelector('[data-act="retry"]')?.addEventListener('click', () => route());
        show();
    }
    pollNotifications();
}
// ---------------------------------------------------------------- live refresh of the current screen
let viewRefresh = null;
let lastRefresh = Date.now();
let refreshTimer;
let refreshing = false;
let pending = false;
function editing() {
    const a = document.activeElement;
    if (!a || !mainEl?.contains(a))
        return false;
    return a.matches('input:not([type=button]):not([type=submit]), textarea, select, [contenteditable="true"]');
}
async function runRefresh() {
    if (!viewRefresh || refreshing)
        return;
    if (document.visibilityState === 'hidden' || editing() || document.querySelector('.sheet-wrap')) {
        pending = true;
        return;
    }
    refreshing = true;
    pending = false;
    const fn = viewRefresh;
    try {
        await fn();
    }
    catch { /* keep the last good screen; the next signal or tick retries */ }
    finally {
        refreshing = false;
        lastRefresh = Date.now();
    }
}
function scheduleRefresh(delay = 600) {
    window.clearTimeout(refreshTimer);
    refreshTimer = window.setTimeout(runRefresh, delay);
}
onSignal((s) => {
    if (s.topic.startsWith('person:'))
        void inbox.refreshInbox();
    scheduleRefresh();
});
// The service worker tells an open window about pushes and taps on notifications.
navigator.serviceWorker?.addEventListener('message', (e) => {
    const m = e.data ?? {};
    if (m.type === 'open' && typeof m.url === 'string') {
        const u = new URL(m.url);
        if (u.origin === location.origin)
            location.hash = u.hash || '#/todo';
    }
    if (m.type === 'push')
        void inbox.refreshInbox(false);
});
// Fallback and safety net: re-read every 30 s without a live connection, every 2 min with one.
window.setInterval(() => {
    if (currentSession())
        void keepFresh().catch(() => undefined);
    let fallback = 30000;
    try {
        fallback = Number(localStorage.getItem('idh-poll-ms')) || 30000;
    }
    catch { /* default */ }
    const every = liveState() === 'live' ? 120000 : fallback;
    if (pending || Date.now() - lastRefresh >= every) {
        runRefresh();
        if (currentSession())
            void inbox.refreshInbox();
    }
}, 5000);
document.addEventListener('visibilitychange', () => {
    if (document.visibilityState !== 'visible')
        return;
    nudgeLive();
    if (pending || Date.now() - lastRefresh > 5000) {
        scheduleRefresh(100);
        pollNotifications();
    }
});
document.addEventListener('focusout', () => { if (pending)
    scheduleRefresh(800); });
let pollTimer;
async function pollNotifications() {
    window.clearTimeout(pollTimer);
    await inbox.refreshInbox();
    pollTimer = window.setTimeout(pollNotifications, liveState() === 'live' ? 120000 : 45000);
}
// Demo databases only (the login page shows these only when the site is in demo mode). The password is the
// published demo password from the README; production sites never render this.
const DEMO_ACCOUNTS = [['res1@demo.idh.test', 'Resident (YL I)'], ['res2@demo.idh.test', 'Resident (YL II)'],
    ['consultant@demo.idh.test', 'Consultant'], ['core@demo.idh.test', 'Training Core'], ['to@demo.idh.test', 'Training Officer'],
    ['chair@demo.idh.test', 'Chair'], ['admin@demo.idh.test', 'Account admin']];
const DEMO_PASSWORD = 'Demo-Portfolio-2027!';
function loginScreen() {
    me = null;
    shellWs = null;
    const app = $('#app');
    app.innerHTML = `<main class="login">
    <div class="login-card">
      <div class="login-brand"><span class="logo" aria-hidden="true">IM</span><div><h1>IDH IM Residency Portfolio</h1><p>Iloilo Doctors’ Hospital, Inc. · Department of Internal Medicine</p></div></div>
      ${isDemo() ? '<p class="demo-banner">Demo with fictional records. See README for demo accounts.</p>' : ''}
      <p class="setup-banner" role="status" hidden></p>
      <form id="login" novalidate>
        <label class="field"><span class="label">Email</span><input name="email" type="email" autocomplete="username" required inputmode="email"></label>
        <label class="field"><span class="label">Password</span><span class="pw"><input name="password" type="password" autocomplete="current-password" required>
          <button type="button" class="link" data-act="showpw" aria-pressed="false">Show</button></span></label>
        <p class="form-error" role="alert" hidden></p>
        <button class="btn btn-primary btn-block" type="submit">Sign in</button>
      </form>
      <button class="link" data-act="reset">Forgot password?</button>
      ${isDemo() ? `<div class="demo-pick"><p class="hint">Try the demo (fictional people) — tap a role to sign in:</p><div class="chips">${DEMO_ACCOUNTS.map(([e, l]) => `<button type="button" class="chip-btn demo-chip" data-demo="${esc(e)}">${esc(l)}</button>`).join('')}</div></div>` : ''}
      <p class="hint">Accounts are created by invitation only. Your roles come from approved assignments.</p>
    </div></main>`;
    const form = $('#login');
    const err = form.querySelector('.form-error');
    void backendStatus().then((st) => {
        const b = app.querySelector('.setup-banner');
        if (!b || st === 'ready')
            return;
        b.textContent = st === 'not_deployed'
            ? 'This site is online, but its database has not been set up yet, so no one can sign in. Administrator: run “Deploy database” in the repository’s GitHub Actions (README → Deploy).'
            : 'Cannot reach the database server. Check your connection, or the Supabase project may be paused.';
        b.hidden = false;
    });
    app.querySelector('[data-act="showpw"]').addEventListener('click', (e) => {
        const pw = form.elements.namedItem('password');
        const b = e.currentTarget;
        const show = pw.type === 'password';
        pw.type = show ? 'text' : 'password';
        b.textContent = show ? 'Hide' : 'Show';
        b.setAttribute('aria-pressed', String(show));
    });
    form.addEventListener('submit', async (e) => {
        e.preventDefault();
        const btn = form.querySelector('button[type=submit]');
        err.hidden = true;
        btn.disabled = true;
        btn.textContent = 'Signing in…';
        try {
            await signIn(form.elements.namedItem('email').value.trim(), form.elements.namedItem('password').value);
            history.replaceState(null, '', location.pathname + '#/');
            await route(true);
        }
        catch (x) {
            err.textContent = x.message;
            err.hidden = false;
        }
        finally {
            btn.disabled = false;
            btn.textContent = 'Sign in';
        }
    });
    app.querySelectorAll('[data-demo]').forEach((b) => b.addEventListener('click', () => {
        form.elements.namedItem('email').value = b.dataset.demo;
        form.elements.namedItem('password').value = DEMO_PASSWORD;
        form.requestSubmit();
    }));
    app.querySelector('[data-act="reset"]').addEventListener('click', async () => {
        const email = form.elements.namedItem('email').value.trim();
        if (!email) {
            err.textContent = 'Enter your email first, then tap “Forgot password?”.';
            err.hidden = false;
            return;
        }
        try {
            await requestPasswordReset(email);
            toast('If that email has an account, a reset link is on its way.');
        }
        catch (x) {
            toast(x.message, 'error');
        }
    });
}
function setPasswordScreen() {
    const app = $('#app');
    if (!currentSession()) {
        location.hash = '#/login';
        return;
    }
    app.innerHTML = `<main class="login"><div class="login-card"><h1>Set your password</h1>
    <p>Choose a password of at least 10 characters to activate your account.</p>
    <form id="setpw"><label class="field"><span class="label">New password</span><input name="pw" type="password" minlength="10" autocomplete="new-password" required></label>
    <label class="field"><span class="label">Repeat password</span><input name="pw2" type="password" minlength="10" autocomplete="new-password" required></label>
    <p class="form-error" role="alert" hidden></p><button class="btn btn-primary btn-block">Save password</button></form></div></main>`;
    const form = $('#setpw');
    const err = form.querySelector('.form-error');
    form.addEventListener('submit', async (e) => {
        e.preventDefault();
        const a = form.elements.namedItem('pw').value, b = form.elements.namedItem('pw2').value;
        if (a.length < 10 || a !== b) {
            err.textContent = a !== b ? 'The passwords do not match.' : 'Use at least 10 characters.';
            err.hidden = false;
            return;
        }
        try {
            await setPassword(a);
            toast('Password saved.');
            history.replaceState(null, '', location.pathname + '#/');
            await route(true);
        }
        catch (x) {
            err.textContent = x.message;
            err.hidden = false;
        }
    });
}
async function boot() {
    takeSessionFromUrl();
    onSession((s) => { if (!s) {
        me = null;
        shellWs = null;
    } });
    window.addEventListener('hashchange', () => route());
    await route(true);
}
boot();
