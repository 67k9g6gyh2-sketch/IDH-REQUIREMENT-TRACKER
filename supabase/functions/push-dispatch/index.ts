// push-dispatch: sends pending notifications as Web Push to each person's registered devices.
// Called by the database (pg_net, right after a notification is created, and by pg_cron every minute) with the shared
// secret in `x-dispatch-secret`. The database checks the secret, decides what is due (quiet hours, already resolved,
// no device) and hands over only title, body, link, tag and badge count — never scores, feedback or patient details.
import { sendPush, type Vapid } from '../_shared/webpush.ts';

const URL_ = Deno.env.get('SUPABASE_URL')!;
const KEY = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;

async function rpc(fn: string, p: unknown) {
  const r = await fetch(`${URL_}/rest/v1/rpc/${fn}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', apikey: KEY, Authorization: `Bearer ${KEY}` },
    body: JSON.stringify({ p }),
  });
  const body = await r.json().catch(() => ({}));
  if (!r.ok) throw new Response(JSON.stringify({ error: body.message ?? `rpc ${fn} failed` }), { status: r.status === 403 ? 403 : 502 });
  return body;
}

Deno.serve(async (req) => {
  if (req.method !== 'POST') return new Response('POST only', { status: 405 });
  const secret = req.headers.get('x-dispatch-secret') ?? '';
  try {
    let sent = 0, failed = 0;
    for (let round = 0; round < 5; round++) {
      const claim = await rpc('push_claim', { secret, limit: 100 });
      const msgs = claim.messages ?? [];
      if (!msgs.length) break;
      const v: Vapid = { publicKey: claim.vapid.public_key, privateKey: claim.vapid.private_key, subject: claim.vapid.subject };
      const results = await Promise.all(msgs.map(async (m: any) => {
        let status = 0;
        try { status = await sendPush({ endpoint: m.endpoint, p256dh: m.p256dh, auth: m.auth, payload: m.payload }, v); } catch { status = 0; }
        if (status >= 200 && status < 300) sent++; else failed++;
        return { subscription_id: m.subscription_id, status };
      }));
      await rpc('push_report', { secret, results });
      if (msgs.length < 100) break;
    }
    return new Response(JSON.stringify({ sent, failed }), { headers: { 'Content-Type': 'application/json' } });
  } catch (e) {
    if (e instanceof Response) return e;
    return new Response(JSON.stringify({ error: String(e) }), { status: 500 });
  }
});
