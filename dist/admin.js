// Account administration (and the Training Officer's roster tools): people, invitations, role assignments, roster import.
// Account administrators manage accounts and roles only; they have no access to evaluations or MSF.
import { rpc, invoke } from './api.js';
import { esc, toast, sheet, badge } from './dom.js';
const ROLES = ['resident', 'consultant', 'training_core', 'training_officer', 'assistant_training_officer', 'section_head', 'chair', 'account_admin'];
export async function screen(ctx, _tab) {
    const [people, ref] = await Promise.all([rpc('admin_people'), rpc('reference_data')]);
    ctx.main.innerHTML = `<h2 class="section-title">People & roles</h2>
    <p class="hint">Roles come only from assignments made here by someone else; nobody can grant themselves a role. Invitations are emailed by the hosted Edge Function <code>admin-invite</code>; the invited person sets a password from the link.</p>
    <div class="actions"><button class="btn btn-primary" data-act="add">Add person</button><button class="btn" data-act="roster">Import roster…</button></div>
    <ul class="rows">${people.map((p) => `<li class="row"><div class="row-main"><div class="row-title">${esc(p.full_name)} ${p.activated ? badge('Active', 'ok') : badge('Invited', 'warn')}</div>
      <div class="row-meta">${esc(p.email)}${p.resident ? ` · ${esc(p.resident.code)} YL ${p.resident.year_level ?? '—'}` : ''}</div>
      <div class="row-meta">${p.roles.map((r) => `<span class="role-chip">${esc(r.role.replace(/_/g, ' '))}${r.section ? ' · ' + esc(r.section) : ''} <button class="link small" data-revoke="${esc(r.id)}" aria-label="Revoke ${esc(r.role)}">✕</button></span>`).join(' ') || '<span class="muted">No roles</span>'}</div></div>
      <div class="row-action">${p.activated ? '' : `<button class="btn" data-invite="${esc(p.id)}">Send invitation</button>`}<button class="btn btn-ghost" data-grant="${esc(p.id)}" data-name="${esc(p.full_name)}">Add role</button></div></li>`).join('')}</ul>`;
    ctx.main.querySelector('[data-act="add"]').addEventListener('click', () => sheet('Add person', `<form id="add">
    <label class="field"><span class="label">Full name</span><input name="full_name" required></label>
    <label class="field"><span class="label">Email</span><input name="email" type="email" required></label>
    <label class="field"><span class="label">Title</span><input name="display_title" placeholder="Consultant, Resident…"></label>
    <button class="btn btn-primary btn-block">Save and invite</button></form>`, (root, close) => {
        root.querySelector('#add').addEventListener('submit', async (e) => {
            e.preventDefault();
            const f = Object.fromEntries(new FormData(e.target));
            try {
                await rpc('admin_upsert_person', f);
                toast('Saved. Tap “Send invitation” to email the activation link.');
                close();
                await screen(ctx, '');
            }
            catch (x) {
                toast(x.message, 'error');
            }
        });
    }));
    ctx.main.querySelectorAll('[data-grant]').forEach((b) => b.addEventListener('click', () => sheet(`Add role — ${b.dataset.name}`, `<form id="grant">
    <label class="field"><span class="label">Role</span><select name="role">${ROLES.map((r) => `<option value="${r}">${r.replace(/_/g, ' ')}</option>`).join('')}</select></label>
    <label class="field"><span class="label">Section / scope (optional)</span><input name="section" placeholder="e.g. Cardiology, YL II"></label>
    <label class="field"><span class="label">Starts</span><input type="date" name="starts_on"></label><label class="field"><span class="label">Ends (optional)</span><input type="date" name="ends_on"></label>
    <label class="field"><span class="label">Reason</span><input name="reason"></label><button class="btn btn-primary btn-block">Grant</button></form>`, (root, close) => {
        root.querySelector('#grant').addEventListener('submit', async (e) => {
            e.preventDefault();
            const f = Object.fromEntries(new FormData(e.target));
            for (const k of Object.keys(f))
                if (f[k] === '')
                    delete f[k];
            try {
                await rpc('admin_grant_role', { ...f, person_id: b.dataset.grant });
                toast('Role granted.');
                close();
                await screen(ctx, '');
            }
            catch (x) {
                toast(x.message, 'error');
            }
        });
    })));
    ctx.main.querySelectorAll('[data-invite]').forEach((b) => b.addEventListener('click', async () => {
        b.setAttribute('disabled', '');
        try {
            await invoke('admin-invite', { person_id: b.dataset.invite, redirect_to: location.origin + location.pathname + '#/set-password' });
            toast('Invitation email sent.');
        }
        catch (x) {
            toast(x.message, 'error');
            b.removeAttribute('disabled');
        }
    }));
    ctx.main.querySelectorAll('[data-revoke]').forEach((b) => b.addEventListener('click', async () => {
        const reason = prompt('Reason for revoking this role:');
        if (reason === null)
            return;
        try {
            await rpc('admin_revoke_role', { id: b.dataset.revoke, reason });
            toast('Role revoked.');
            await screen(ctx, '');
        }
        catch (x) {
            toast(x.message, 'error');
        }
    }));
    ctx.main.querySelector('[data-act="roster"]').addEventListener('click', () => sheet('Import roster', `<form id="roster">
    <p class="hint">Paste CSV with a header row: <code>email,full_name,resident_code,year_level,section,training_started_on</code>. You will see a preview before anything changes.</p>
    <label class="field"><span class="label">Academic year</span><select name="ay">${ref.academic_years.map((y) => `<option value="${esc(y.id)}">${esc(y.label)}</option>`).join('')}</select></label>
    <label class="field"><span class="label">CSV</span><textarea name="csv" rows="8"></textarea></label>
    <div id="preview"></div><button class="btn" data-mode="preview">Preview</button> <button class="btn btn-primary" data-mode="apply" disabled>Apply</button></form>`, (root) => {
        const form = root.querySelector('#roster');
        let rows = [];
        form.addEventListener('click', async (e) => {
            const btn = e.target.closest('button[data-mode]');
            if (!btn)
                return;
            e.preventDefault();
            const f = new FormData(form);
            if (btn.dataset.mode === 'preview')
                rows = parseCsv(String(f.get('csv') || ''));
            try {
                const out = await rpc('import_roster', { academic_year_id: f.get('ay'), rows, preview: btn.dataset.mode === 'preview' });
                root.querySelector('#preview').innerHTML = `<table class="simple"><thead><tr><th>Email</th><th>Name</th><th>YL</th><th>Action</th><th>Problems</th></tr></thead><tbody>${out.rows.map((r) => `<tr><td>${esc(r.email)}</td><td>${esc(r.full_name)}</td><td>${esc(r.year_level)}</td><td>${esc(r.action)}</td><td>${esc((r.problems || []).join('; '))}</td></tr>`).join('')}</tbody></table>
          ${out.preview ? '' : `<p>${out.applied} rows applied.</p>`}`;
                form.querySelector('[data-mode="apply"]').disabled = !out.preview || !out.rows.some((r) => r.action !== 'skip');
                if (!out.preview) {
                    toast(`${out.applied} rows applied.`);
                    await screen(ctx, '');
                }
            }
            catch (x) {
                toast(x.message, 'error');
            }
        });
    }));
}
export function parseCsv(text) {
    const lines = text.split(/\r?\n/).filter((l) => l.trim());
    if (lines.length < 2)
        return [];
    const split = (l) => {
        const out = [];
        let cur = '', q = false;
        for (let i = 0; i < l.length; i++) {
            const c = l[i];
            if (q) {
                if (c === '"' && l[i + 1] === '"') {
                    cur += '"';
                    i++;
                }
                else if (c === '"')
                    q = false;
                else
                    cur += c;
            }
            else if (c === '"')
                q = true;
            else if (c === ',') {
                out.push(cur);
                cur = '';
            }
            else
                cur += c;
        }
        out.push(cur);
        return out.map((s) => s.trim());
    };
    const head = split(lines[0]).map((h) => h.toLowerCase());
    return lines.slice(1).map((l) => Object.fromEntries(split(l).map((v, i) => [head[i], v])));
}
