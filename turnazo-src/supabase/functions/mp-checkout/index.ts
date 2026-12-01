// Crea el pago en Mercado Pago (Checkout Pro) para un pago ya preparado con begin_payment.
// La plata va a la cuenta del predio y el cargo de servicio (marketplace_fee) a la cuenta de la plataforma.
import { db, json, cors, sellerToken, MP, SUPABASE_URL, SITE_URL } from '../_shared/mp.ts';

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  try {
    const { payment_id, back } = await req.json();
    const { data: p } = await db.from('payments').select('*').eq('id', payment_id).single();
    if (!p || p.status !== 'created' || p.mode !== 'mp') return json({ error: 'payment_not_payable' }, 400);
    const { data: b } = await db.from('bookings').select('*, courts(name, kind), venues(name, slug)').eq('id', p.booking_id).single();
    if (!b || b.status === 'cancelled') return json({ error: 'booking_cancelled' }, 400);

    const when = new Date(b.starts_at).toLocaleString('es-AR', { timeZone: 'America/Argentina/Buenos_Aires', weekday: 'short', day: 'numeric', month: 'numeric', hour: '2-digit', minute: '2-digit' });
    const title = `Fútbol ${b.courts.kind === 'f5' ? '5' : '8'} · ${b.courts.name} · ${when}` + (p.spots_n > 1 ? ` (${p.spots_n} lugares)` : '');
    const backUrl = typeof back === 'string' && SITE_URL && back.startsWith(SITE_URL) ? back : `${SITE_URL}/?v=${b.venues.slug}`;
    const sep = backUrl.includes('?') ? '&' : '?';
    const token = await sellerToken(p.venue_id);

    const pref = {
      items: [{ id: p.id, title, description: `${b.venues.name} · seña/turno`, quantity: 1, unit_price: p.amount + p.fee, currency_id: 'ARS' }],
      marketplace_fee: p.fee,
      external_reference: p.id,
      notification_url: `${SUPABASE_URL}/functions/v1/mp-webhook`,
      back_urls: { success: `${backUrl}${sep}pago=ok`, pending: `${backUrl}${sep}pago=pendiente`, failure: `${backUrl}${sep}pago=error` },
      auto_return: 'approved',
      payer: { name: p.payer_name },
      expires: true,
      expiration_date_to: new Date(Date.now() + 15 * 60000).toISOString(),
      statement_descriptor: 'TURNAZO',
    };
    const r = await fetch(`${MP}/checkout/preferences`, {
      method: 'POST',
      headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json', 'X-Idempotency-Key': `pref-${p.id}` },
      body: JSON.stringify(pref),
    });
    const out = await r.json();
    if (!r.ok) return json({ error: 'mp_error', detail: out?.message ?? out }, 502);
    await db.from('payments').update({ mp_preference_id: out.id, updated_at: new Date().toISOString() }).eq('id', p.id);
    return json({ init_point: out.init_point, preference_id: out.id });
  } catch (e) {
    return json({ error: String((e as Error).message ?? e) }, 500);
  }
});
