// Servidor local que imita la API de Supabase (solo RPC) usando PGlite con el schema real.
// Sirve para probar la página sin conexión a Supabase.
import { PGlite } from '@electric-sql/pglite';
import http from 'http';
import fs from 'fs';
const db = new PGlite();
await db.exec(`
  create role anon nologin; create role authenticated nologin; create role service_role nologin;
  create schema auth;
  create table auth.users (id uuid primary key default gen_random_uuid(), email text);
  create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
  grant usage on schema public, auth to anon, authenticated, service_role;
  alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
  alter default privileges in schema public grant execute on functions to anon, authenticated, service_role;
  create publication supabase_realtime;`);
await db.exec(fs.readFileSync(new URL('../supabase/schema.sql', import.meta.url), 'utf8'));
const cors = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': '*', 'Access-Control-Allow-Methods': '*', 'Content-Type': 'application/json' };
const port = +process.argv[2] || 8790;
http.createServer(async (req, res) => {
  if (req.method === 'OPTIONS') { res.writeHead(204, cors); return res.end() }
  let body = ''; for await (const c of req) body += c;
  const url = new URL(req.url, 'http://x');
  const send = (code, obj) => { res.writeHead(code, cors); res.end(JSON.stringify(obj)) };
  if (url.pathname.startsWith('/functions/v1/')) return send(200, { processed: {} });
  if (url.pathname === '/__sql') { const r = await db.query(body); return send(200, r.rows) }   // solo para el test
  const m = url.pathname.match(/^\/rest\/v1\/rpc\/(\w+)$/);
  if (!m) return send(404, { message: 'not mocked' });
  const args = body ? JSON.parse(body) : {};
  const names = Object.keys(args);
  const sql = `select to_jsonb(public.${m[1]}(${names.map((n, i) => `${n} => $${i + 1}`).join(', ')})) as r`;
  try {
    await db.exec('set role anon');
    const r = await db.query(sql, names.map(n => args[n]));
    send(200, r.rows[0].r);
  } catch (e) { send(400, { message: e.message, code: 'P0001' }) }
  finally { await db.exec('reset role') }
}).listen(port, () => console.log('mock on', port));
