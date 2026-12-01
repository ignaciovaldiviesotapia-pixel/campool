// El dueño del predio toca "Conectar Mercado Pago", autoriza en Mercado Pago y vuelve acá.
// Guardamos su token (solo lo ve el servidor) y el predio pasa a cobrar con Mercado Pago.
import { db, MP, SUPABASE_URL, SITE_URL } from '../_shared/mp.ts';

const back = (q: string) => Response.redirect(`${SITE_URL}/?admin=1&mp=${q}`, 302);

Deno.serve(async (req) => {
  const url = new URL(req.url);
  const code = url.searchParams.get('code'), state = url.searchParams.get('state');
  if (!code || !state) return back('cancelado');
  const { data: s } = await db.from('venue_secrets').select('venue_id').eq('oauth_state', state).single();
  if (!s) return back('vencido');

  const r = await fetch(`${MP}/oauth/token`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      client_id: Deno.env.get('MP_CLIENT_ID'), client_secret: Deno.env.get('MP_CLIENT_SECRET'),
      grant_type: 'authorization_code', code, redirect_uri: `${SUPABASE_URL}/functions/v1/mp-oauth`,
    }),
  });
  const t = await r.json();
  if (!r.ok || !t.access_token) return back('error');

  await db.from('venue_secrets').update({
    access_token: t.access_token, refresh_token: t.refresh_token, public_key: t.public_key ?? null,
    mp_user_id: t.user_id, oauth_state: null,
    expires_at: new Date(Date.now() + (t.expires_in ?? 15552000) * 1000).toISOString(), updated_at: new Date().toISOString(),
  }).eq('venue_id', s.venue_id);
  await db.from('venues').update({ mp_connected: true, pay_mode: 'mp' }).eq('id', s.venue_id);
  await db.from('events').insert({ venue_id: s.venue_id, text: 'Mercado Pago conectado: los pagos entran directo en la cuenta del predio' });
  return back('ok');
});
