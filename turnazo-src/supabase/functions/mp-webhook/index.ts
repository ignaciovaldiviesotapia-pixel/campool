// Recibe los avisos de Mercado Pago. Solo marca un lugar como pagado si Mercado Pago confirma
// el pago consultándolo con el token del predio (nunca se confía en lo que manda el navegador).
import { db, json, sellerToken, processRefunds, MP } from '../_shared/mp.ts';

async function validSignature(req: Request, dataId: string): Promise<boolean> {
  const secret = Deno.env.get('MP_WEBHOOK_SECRET');
  if (!secret) return true; // si no se configuró la clave, se valida igual consultando el pago a MP
  const sig = req.headers.get('x-signature') || '', rid = req.headers.get('x-request-id') || '';
  const parts = Object.fromEntries(sig.split(',').map((x) => x.trim().split('=') as [string, string]));
  if (!parts.ts || !parts.v1) return false;
  let manifest = '';
  if (dataId) manifest += `id:${dataId.toLowerCase()};`;
  if (rid) manifest += `request-id:${rid};`;
  manifest += `ts:${parts.ts};`;
  const key = await crypto.subtle.importKey('raw', new TextEncoder().encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const mac = await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(manifest));
  const hex = [...new Uint8Array(mac)].map((b) => b.toString(16).padStart(2, '0')).join('');
  return hex === parts.v1;
}

Deno.serve(async (req) => {
  const url = new URL(req.url);
  let body: Record<string, any> = {};
  try { body = await req.json(); } catch { /* algunos avisos vienen sin cuerpo */ }
  const type = body.type || body.topic || url.searchParams.get('type') || url.searchParams.get('topic');
  const id = String(body?.data?.id ?? url.searchParams.get('data.id') ?? url.searchParams.get('id') ?? '');
  if (type !== 'payment' || !id) return json({ ignored: true });
  if (!(await validSignature(req, id))) return json({ error: 'bad_signature' }, 401);

  // ¿De qué predio es? Por el user_id del vendedor; si no viene, se prueba con cada predio conectado.
  let venues: { venue_id: string }[] = [];
  if (body.user_id) {
    const { data } = await db.from('venue_secrets').select('venue_id').eq('mp_user_id', body.user_id);
    venues = data ?? [];
  }
  if (!venues.length) {
    const { data } = await db.from('venue_secrets').select('venue_id').not('access_token', 'is', null);
    venues = data ?? [];
  }

  for (const v of venues) {
    const token = await sellerToken(v.venue_id).catch(() => null);
    if (!token) continue;
    const r = await fetch(`${MP}/v1/payments/${id}`, { headers: { Authorization: `Bearer ${token}` } });
    if (!r.ok) continue;
    const pay = await r.json();
    const ref = pay.external_reference;
    if (!ref) return json({ ignored: 'no_reference' });
    const { data: p } = await db.from('payments').select('*').eq('id', ref).single();
    if (!p || p.venue_id !== v.venue_id) return json({ ignored: 'unknown_payment' });

    if (pay.status === 'approved') {
      if (Number(pay.transaction_amount) + 0.01 < p.amount + p.fee) return json({ error: 'amount_mismatch' }, 400);
      const { data: res, error } = await db.rpc('apply_payment', { p_payment: p.id, p_mp_id: String(pay.id) });
      if (error) return json({ error: error.message }, 500);
      await processRefunds(v.venue_id);
      return json({ ok: true, result: res });
    }
    if (['rejected', 'cancelled'].includes(pay.status) && p.status === 'created') {
      await db.from('payments').update({ status: 'rejected', mp_payment_id: String(pay.id), updated_at: new Date().toISOString() }).eq('id', p.id);
    }
    return json({ ok: true, status: pay.status });
  }
  return json({ ignored: 'payment_not_found' });
});
