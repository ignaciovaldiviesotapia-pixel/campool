import { PGlite } from '@electric-sql/pglite';
import fs from 'fs';
const db = new PGlite();
const schema = fs.readFileSync('../supabase/schema.sql', 'utf8');
await db.exec(`
  create role anon nologin; create role authenticated nologin; create role service_role nologin;
  create schema auth;
  create table auth.users (id uuid primary key default gen_random_uuid(), email text);
  create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
  grant usage on schema public, auth to anon, authenticated, service_role;
  alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
  alter default privileges in schema public grant execute on functions to anon, authenticated, service_role;
  create publication supabase_realtime;
`);
await db.exec(schema); await db.exec(schema);
let pass = 0, fail = 0;
const ok = (n, c, x = '') => { c ? pass++ : fail++; console.log((c ? 'ok   ' : 'FAIL ') + n + (c ? '' : ' ' + JSON.stringify(x))); };
async function as(role, uid, sql, params = []) {
  await db.exec(`set role ${role}; select set_config('request.jwt.claim.sub', '${uid || ''}', false);`);
  try { const r = await db.query(sql, params); return { rows: r.rows }; } catch (e) { return { err: e.message }; } finally { await db.exec('reset role'); }
}
const anon = (sql, p) => as('anon', null, sql, p);
const one = async (sql, p) => { const r = await anon(sql, p); return r.err ? { err: r.err } : Object.values(r.rows[0])[0]; };

const V = await one(`select venue_public('potrero-norte')`);
ok('predio de ejemplo con 5 canchas', V.courts.length === 5, V);
ok('no muestra el código de admin', !JSON.stringify(V).includes('FUTBOL'));
const c1 = V.courts[0].id, c4 = V.courts[3].id;
// fecha de pasado mañana, 21:00 hora Argentina
const day = (await db.query(`select ((now() at time zone tz())::date + 2) as d`)).rows[0].d;
const dstr = day.toISOString().slice(0, 10);
const t21 = (await db.query(`select (($1::date + time '21:00') at time zone tz()) as t`, [dstr])).rows[0].t.toISOString();
const t14 = (await db.query(`select (($1::date + time '14:00') at time zone tz()) as t`, [dstr])).rows[0].t.toISOString();
const t00 = (await db.query(`select (($1::date + 1 + time '00:00') at time zone tz()) as t`, [dstr])).rows[0].t.toISOString();

let av = await one(`select availability('potrero-norte', $1)`, [dstr]);
ok('grilla: 15 turnos x 5 canchas', av.length === 75, av.length);
ok('precio noche 95000 y día 70000', av.find(x => x.court === c1 && new Date(x.t).toISOString() === t21).price === 95000 && av.find(x => x.court === c1 && new Date(x.t).toISOString() === t14).price === 70000);
ok('turno 00:00 existe y es de noche', av.find(x => x.court === c1 && new Date(x.t).toISOString() === t00)?.price === 95000);

// validaciones
ok('sin nombre falla', (await one(`select create_booking('potrero-norte',$1,$2,'X','1155551234')`, [c1, t21])).err?.includes('name_required'));
ok('sin celular falla', (await one(`select create_booking('potrero-norte',$1,$2,'Ignacio V','123')`, [c1, t21])).err?.includes('phone_required'));
const t2130 = new Date(new Date(t21).getTime() + 30 * 60000).toISOString();
ok('horario raro falla', (await one(`select create_booking('potrero-norte',$1,$2,'Ignacio V','1155551234')`, [c1, t2130])).err?.includes('bad_time'));

// reserva dividida: toda la cancha entre 12
const B = await one(`select create_booking('potrero-norte',$1,$2,'Ignacio Valdivieso','11 5555-1234','total','split',12)`, [c1, t21]);
ok('reserva creada', B.booking_id && B.org_key && B.match_token, B);
ok('cada uno paga 95000/12 redondeado arriba = 8000', B.share === 8000 && B.fee === 300, B);
av = await one(`select availability('potrero-norte', $1)`, [dstr]);
ok('el horario aparece ocupado mientras paga', av.find(x => x.court === c1 && new Date(x.t).toISOString() === t21).state === 'taken');
ok('otro no puede reservar el mismo horario', (await one(`select create_booking('potrero-norte',$1,$2,'Otro Tipo','1166667777')`, [c1, t21])).err?.includes('taken'));
let M = await one(`select match_info($1)`, [B.match_token]);
ok('link del partido: 12 lugares, el 1 pendiente', M.spots.length === 12 && M.spots[0].state === 'pending' && M.spots[0].name === 'Ignacio Valdivieso');
ok('no se puede tomar lugar antes de que pague el organizador', (await one(`select take_spot($1,2,'Martín Sosa','1100000000')`, [B.match_token])).err?.includes('not_ready'));

// pago del organizador (modo prueba)
const P1 = await one(`select begin_payment($1)`, [B.spot_key]);
ok('pago preparado: 8000 + 300', P1.amount === 8000 && P1.fee === 300 && P1.mode === 'test', P1);
ok('apply_payment no se puede llamar desde la web', (await anon(`select apply_payment($1)`, [P1.payment_id])).err?.includes('permission'));
ok('confirmar pago de prueba', (await one(`select confirm_test_payment($1)`, [P1.payment_id])) === 'approved');
ok('confirmar dos veces no duplica', (await one(`select confirm_test_payment($1)`, [P1.payment_id])) === 'approved');
M = await one(`select match_info($1)`, [B.match_token]);
ok('reserva confirmada, lugar 1 pagado', M.status === 'confirmed' && M.spots[0].state === 'paid');

// un amigo toma un lugar
const T = await one(`select take_spot($1,5,'Martín Sosa','1100000000')`, [B.match_token]);
ok('amigo toma el lugar 5', T.spot_key && T.amount === 8000, T);
ok('otro no puede tomar el mismo lugar', (await one(`select take_spot($1,5,'Pepe Gómez','1100000001')`, [B.match_token])).err?.includes('spot_taken'));
const P2 = await one(`select begin_payment($1)`, [T.spot_key]);
await one(`select confirm_test_payment($1)`, [P2.payment_id]);
M = await one(`select match_info($1)`, [B.match_token]);
ok('Martín figura como pagado en el lugar 5', M.spots[4].state === 'paid' && M.spots[4].name === 'Martín Sosa');

// me bajo
ok('el organizador no se puede bajar', (await one(`select drop_spot($1)`, [B.spot_key])).err?.includes('organizer_cannot_drop'));
ok('Martín se baja', (await one(`select drop_spot($1)`, [T.spot_key])).ok === true);
M = await one(`select match_info($1)`, [B.match_token]);
ok('lugar 5 libre y dice que se bajó Martín', M.spots[4].state === 'free' && M.spots[4].left === 'Martín Sosa');
let pay2 = (await db.query(`select status from payments where id=$1`, [P2.payment_id])).rows[0].status;
ok('la plata de Martín todavía no se devuelve', pay2 === 'approved');
const T2 = await one(`select take_spot($1,5,'Lucía Pérez','1100000002')`, [B.match_token]);
const P3 = await one(`select begin_payment($1)`, [T2.spot_key]);
await one(`select confirm_test_payment($1)`, [P3.payment_id]);
pay2 = (await db.query(`select status from payments where id=$1`, [P2.payment_id])).rows[0].status;
ok('cuando Lucía toma el lugar, se pide devolver lo de Martín', pay2 === 'refund_requested');

// lugar pendiente vencido vuelve a estar libre; pago tardío se devuelve
const T3 = await one(`select take_spot($1,7,'Tardío Pérez','1100000003')`, [B.match_token]);
const P4 = await one(`select begin_payment($1)`, [T3.spot_key]);
await db.exec(`update spots set pending_until = now() - interval '1 minute' where spot_key = '${T3.spot_key}'`);
const T4 = await one(`select take_spot($1,7,'Rápido Díaz','1100000004')`, [B.match_token]);
ok('lugar vencido lo puede tomar otro', !!T4.spot_key, T4);
ok('el pago tardío se marca para devolver', (await one(`select confirm_test_payment($1)`, [P4.payment_id])) === 'refund_requested');

// organizador cubre lo que falta
const cov = await one(`select cover_rest($1)`, [B.org_key]);
ok('cubrir: toma todos los libres (9)', cov.spots === 9, cov);
const P5 = await one(`select begin_payment($1)`, [cov.spot_key]);
ok('pago de cubrir = 9 x 8000', P5.amount === 72000, P5);
await one(`select confirm_test_payment($1)`, [P5.payment_id]);
M = await one(`select match_info($1)`, [B.match_token]);
ok('todos pagos menos el 7 (pendiente de Rápido)', M.spots.filter(s => s.state === 'paid').length === 11);

// mis reservas
const mine = await one(`select my_bookings($1)`, [[B.org_key]]);
ok('mis reservas devuelve la mía', mine.length === 1 && mine[0].token === B.match_token);
ok('con una clave falsa no ve nada', (await one(`select my_bookings($1)`, [['00000000-0000-0000-0000-000000000000']])).length === 0);

// solo seña, paga uno
const B2 = await one(`select create_booking('potrero-norte',$1,$2,'Juan Pérez','1144443333','sena','solo',10,true,true)`, [c4, t21]);
ok('fútbol 8, solo seña, paga uno: 30% de 160000 = 48000', B2.share === 48000 && B2.players === 1, B2);
ok('pedido de turno fijo creado', (await db.query(`select count(*)::int n from fixed_requests`)).rows[0].n === 1);

// reserva vencida libera el horario
const B3 = await one(`select create_booking('potrero-norte',$1,$2,'Lento Gómez','1133332222','total','solo')`, [c1, t14]);
await db.exec(`update bookings set hold_until = now() - interval '1 minute' where id = '${B3.booking_id}'`);
av = await one(`select availability('potrero-norte', $1)`, [dstr]);
ok('reserva sin pagar vencida vuelve a estar libre', av.find(x => x.court === c1 && new Date(x.t).toISOString() === t14).state === 'free');
const B4 = await one(`select create_booking('potrero-norte',$1,$2,'Rápida López','1133332223','total','solo')`, [c1, t14]);
ok('y otro la puede reservar', !!B4.booking_id, B4);

// cancelar con más de 24 h: se devuelve
const can = await one(`select cancel_booking($1)`, [B.org_key]);
ok('cancelar con tiempo devuelve', can.refund === true, can);
const st = (await db.query(`select array_agg(distinct status) s from payments where booking_id=$1`, [B.booking_id])).rows[0].s;
ok('todos los pagos aprobados pasan a devolver', !st.includes('approved'), st);
ok('el link del partido cancelado ya no muestra nada', (await one(`select match_info($1)`, [B.match_token])) === null);

// lectura directa de tablas desde la web: bloqueada
ok('anónimo no lee reservas', (await anon(`select * from bookings`)).rows?.length === 0);
ok('anónimo no lee claves de Mercado Pago', (await anon(`select * from venue_secrets`)).rows?.length === 0);

// administración
const U = (await db.query(`insert into auth.users (email) values ('dueno@gmail.com') returning id`)).rows[0].id;
const X = (await db.query(`insert into auth.users (email) values ('otro@gmail.com') returning id`)).rows[0].id;
const adm = (sql, p) => as('authenticated', U, sql, p);
ok('sin código no es admin', (await as('authenticated', X, `select claim_admin('potrero-norte','HOLA')`)).err?.includes('bad_code'));
ok('con FUTBOL2026 (minúsculas) es admin', !(await adm(`select claim_admin('potrero-norte','futbol2026')`)).err);
const vid = V.id;
const dayA = await adm(`select admin_day($1,$2)`, [vid, dstr]);
ok('admin ve el día con nombres y teléfonos', dayA.rows[0].admin_day.bookings.some(b => b.name === 'Juan Pérez' && b.phone === '1144443333'), dayA);
ok('otro usuario no ve el día', (await as('authenticated', X, `select admin_day($1,$2)`, [vid, dstr])).err?.includes('not_admin'));
ok('admin lee reservas con RLS', (await adm(`select count(*)::int n from bookings`)).rows[0].n >= 1);
ok('otro usuario no lee reservas', (await as('authenticated', X, `select count(*)::int n from bookings`)).rows[0].n === 0);
const t18 = (await db.query(`select (($1::date + time '18:00') at time zone tz()) as t`, [dstr])).rows[0].t.toISOString();
{const r=await adm(`select admin_book($1,$2,$3,'Leo Díaz','1122223333','cash')`, [vid, c1, t18]);ok('reserva por teléfono', !r.err, r.err);}
ok('no se puede pisar un turno', (await adm(`select admin_book($1,$2,$3,'Otro','1','none')`, [vid, c1, t18])).err?.includes('taken'));
ok('bloquear horario', !(await adm(`select admin_block($1,$2,$3,'Torneo')`, [vid, c4, t18])).err);
ok('horario bloqueado no se puede reservar', (await one(`select create_booking('potrero-norte',$1,$2,'Ana Gómez','1155554444')`, [c4, t18])).err?.includes('blocked'));
ok('cambiar seña a 50%', !(await adm(`select admin_settings($1,$2)`, [vid, JSON.stringify({ sena_pct: 50, fee: 0 })])).err);
const V2 = await one(`select venue_public('potrero-norte')`);
ok('seña 50% y el cargo de servicio NO cambió', V2.sena_pct === 50 && V2.fee === 300, V2);
ok('cambiar precio de cancha', !(await adm(`select admin_court_price($1,80000,100000)`, [c1])).err);
ok('otro usuario no cambia precios', (await as('authenticated', X, `select admin_court_price($1,1,1)`, [c1])).err?.includes('not_admin'));
const fx = (await db.query(`select id from fixed_requests limit 1`)).rows[0].id;
ok('aprobar turno fijo', !(await adm(`select admin_fixed_set($1,'approved')`, [fx])).err);
const bid = (await db.query(`select id from bookings where org_name='Leo Díaz'`)).rows[0].id;
ok('marcar cobrado en el predio', !(await adm(`select admin_mark($1,'paid_venue')`, [bid])).err);
ok('conectar MP devuelve state', typeof (await adm(`select start_mp_connect($1)`, [vid])).rows[0].start_mp_connect === 'string');
ok('admin no puede leer claves de MP', (await adm(`select * from venue_secrets`)).rows.length === 0);
ok('movimientos registrados', (await adm(`select count(*)::int n from events`)).rows[0].n >= 5);
ok('esperar turno', (await one(`select join_waitlist('potrero-norte',$1,$2,'Pepe Argento','1199998888')`, [c4, t21])) === true);

console.log(`\n${pass} ok, ${fail} fallas`);
process.exit(fail ? 1 : 0);
