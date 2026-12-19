// admin-invite: emails an activation link to a person already recorded in the directory.
// The browser never holds the service key; this function does (SUPABASE_SERVICE_ROLE_KEY is provided to Edge Functions).
// The caller must be signed in and hold account_admin or training_officer, checked through the database itself.
// Roles are NOT granted here: they come only from role assignments made in the app by someone else.
import { createClient } from 'npm:@supabase/supabase-js@2';

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const reply = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  if (req.method !== 'POST') return reply(405, { message: 'Use POST.' });
  const url = Deno.env.get('SUPABASE_URL')!;
  const anon = Deno.env.get('SUPABASE_ANON_KEY')!;
  const service = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
  const asCaller = createClient(url, anon, { global: { headers: { Authorization: req.headers.get('Authorization') ?? '' } }, auth: { persistSession: false } });

  const { data: me, error: meErr } = await asCaller.rpc('whoami', { p: {} });
  if (meErr || !me) return reply(401, { message: 'Sign in again.' });
  const roles: string[] = (me.roles ?? []).map((r: { role: string }) => r.role);
  if (!roles.includes('account_admin') && !roles.includes('training_officer')) return reply(403, { message: 'Only account administrators or the Training Officer can send invitations.' });

  let body: { person_id?: string; redirect_to?: string };
  try { body = await req.json(); } catch { return reply(400, { message: 'Invalid JSON.' }); }
  if (!body.person_id || !/^[0-9a-f-]{36}$/i.test(body.person_id)) return reply(400, { message: 'person_id is required.' });

  // the directory (with emails) is read as the caller, so the database's own permission check applies
  const { data: people, error: pErr } = await asCaller.rpc('admin_people', { p: {} });
  if (pErr) return reply(403, { message: pErr.message });
  const person = (people as Array<{ id: string; email: string; activated: boolean }>).find((p) => p.id === body.person_id);
  if (!person) return reply(404, { message: 'Person not found.' });
  if (person.activated) return reply(409, { message: 'This account is already active.' });

  const admin = createClient(url, service, { auth: { persistSession: false } });
  const allowed = (Deno.env.get('INVITE_REDIRECT_ORIGIN') ?? '').split(',').map((s) => s.trim()).filter(Boolean);
  const redirectTo = body.redirect_to && allowed.some((o) => body.redirect_to!.startsWith(o)) ? body.redirect_to : undefined;
  const { error } = await admin.auth.admin.inviteUserByEmail(person.email, redirectTo ? { redirectTo } : undefined);
  if (error) return reply(400, { message: error.message });
  return reply(200, { ok: true });
});
