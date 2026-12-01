// Ayudas compartidas para hablar con Mercado Pago desde las Edge Functions.
import { createClient } from 'npm:@supabase/supabase-js@2.49.4';

export const SUPABASE_URL = Deno.env.get('SUPABASE_URL')!;
export const db = createClient(SUPABASE_URL, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
export const SITE_URL = (Deno.env.get('SITE_URL') || '').replace(/\/$/, '');
export const MP = 'https://api.mercadopago.com';

export const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, GET, OPTIONS',
};
export const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, 'Content-Type': 'application/json' } });

// Token del predio (lo renueva si está por vencer).
export async function sellerToken(venueId: string): Promise<string> {
  const { data: s, error } = await db.from('venue_secrets').select('*').eq('venue_id', venueId).single();
  if (error || !s?.access_token) throw new Error('mp_not_connected');
  const soon = s.expires_at && new Date(s.expires_at).getTime() < Date.now() + 7 * 864e5;
  if (!soon || !s.refresh_token) return s.access_token;
  const r = await fetch(`${MP}/oauth/token`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      client_id: Deno.env.get('MP_CLIENT_ID'), client_secret: Deno.env.get('MP_CLIENT_SECRET'),
      grant_type: 'refresh_token', refresh_token: s.refresh_token,
    }),
  });
  const t = await r.json();
  if (!r.ok || !t.access_token) return s.access_token; // si falla, se usa el actual
  await db.from('venue_secrets').update({
    access_token: t.access_token, refresh_token: t.refresh_token ?? s.refresh_token,
    expires_at: new Date(Date.now() + (t.expires_in ?? 15552000) * 1000).toISOString(), updated_at: new Date().toISOString(),
  }).eq('venue_id', venueId);
  return t.access_token;
}

// Procesa las devoluciones pendientes (de un predio o de todos).
export async function processRefunds(venueId?: string) {
  let q = db.from('payments').select('*').eq('status', 'refund_requested').limit(50);
  if (venueId) q = q.eq('venue_id', venueId);
  const { data: list } = await q;
  const out: Record<string, string> = {};
  for (const p of list ?? []) {
    try {
      if (p.mode === 'test' || !p.mp_payment_id) {
        await db.from('payments').update({ status: 'refunded', updated_at: new Date().toISOString() }).eq('id', p.id);
        out[p.id] = 'refunded'; continue;
      }
      const token = await sellerToken(p.venue_id);
      const r = await fetch(`${MP}/v1/payments/${p.mp_payment_id}/refunds`, {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json', 'X-Idempotency-Key': `refund-${p.id}` },
        body: '{}',
      });
      if (r.ok) {
        await db.from('payments').update({ status: 'refunded', updated_at: new Date().toISOString() }).eq('id', p.id);
        await db.from('events').insert({ venue_id: p.venue_id, text: `Se devolvieron $${(p.amount + p.fee).toLocaleString('es-AR')} a ${p.payer_name}` });
        out[p.id] = 'refunded';
      } else out[p.id] = 'error ' + r.status;
    } catch (e) { out[p.id] = String(e); }
  }
  return out;
}
