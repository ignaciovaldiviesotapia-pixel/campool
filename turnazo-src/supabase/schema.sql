-- ============================================================
-- Turnazo: reservas de canchas con pago dividido y Mercado Pago
-- Se puede correr varias veces (no borra datos).
-- ============================================================

-- ---------- Tablas ----------
create table if not exists venues (
  id uuid primary key default gen_random_uuid(),
  slug text unique not null check (slug ~ '^[a-z0-9-]{3,40}$'),
  name text not null,
  area text not null default '',
  admin_code text not null,                       -- código para que el dueño se haga administrador
  sena_pct int not null default 30 check (sena_pct between 0 and 100),
  cancel_h int not null default 24 check (cancel_h between 0 and 168),
  night_from int not null default 18 check (night_from between 0 and 24),
  hold_min int not null default 10 check (hold_min between 3 and 60),
  pay_by_h int not null default 3 check (pay_by_h between 0 and 48),
  open_from int not null default 600,             -- minutos desde las 00:00 (600 = 10:00)
  open_to int not null default 1440,              -- último turno empieza acá (1440 = 00:00)
  slot_min int not null default 60,
  extras_price int not null default 5000,
  fee int not null default 300 check (fee between 0 and 5000),   -- cargo de servicio por pago (plataforma)
  pay_mode text not null default 'test' check (pay_mode in ('test','mp')),
  mp_connected boolean not null default false,
  created_at timestamptz not null default now()
);

-- Claves de Mercado Pago de cada predio: nadie las puede leer desde la web (solo el servidor).
create table if not exists venue_secrets (
  venue_id uuid primary key references venues on delete cascade,
  mp_user_id bigint unique,
  access_token text, refresh_token text, public_key text,
  expires_at timestamptz,
  oauth_state text unique,
  updated_at timestamptz not null default now()
);

create table if not exists venue_admins (
  venue_id uuid references venues on delete cascade,
  user_id uuid references auth.users on delete cascade,
  primary key (venue_id, user_id)
);

create table if not exists courts (
  id uuid primary key default gen_random_uuid(),
  venue_id uuid not null references venues on delete cascade,
  name text not null,
  kind text not null check (kind in ('f5','f8')),
  price_day int not null check (price_day >= 0),
  price_night int not null check (price_night >= 0),
  sort int not null default 0,
  active boolean not null default true
);

create table if not exists bookings (
  id uuid primary key default gen_random_uuid(),
  venue_id uuid not null references venues on delete cascade,
  court_id uuid not null references courts on delete cascade,
  starts_at timestamptz not null,
  status text not null default 'hold' check (status in ('hold','confirmed','cancelled')),
  hold_until timestamptz,
  source text not null default 'web' check (source in ('web','admin')),
  org_name text not null check (length(org_name) between 2 and 60),
  org_phone text not null default '',
  org_key uuid not null default gen_random_uuid(),       -- secreto del organizador (queda en su celular)
  match_token text not null unique default replace(gen_random_uuid()::text, '-', ''),  -- link del partido
  pay_what text not null default 'total' check (pay_what in ('sena','total')),
  pay_who text not null default 'split' check (pay_who in ('split','solo')),
  players int not null default 1 check (players between 1 and 30),
  total int not null, sena int not null, share int not null,
  extras int not null default 0,
  offline_paid int not null default 0,                   -- lo que se pagó en el predio (efectivo/transferencia)
  admin_note text not null default '',
  paid_venue boolean not null default false,             -- ya se cobró todo en el predio
  no_show boolean not null default false,
  pay_cut timestamptz,                                   -- hasta cuándo se puede pagar online
  closed boolean not null default false,
  fixed_req boolean not null default false,
  cancelled_at timestamptz,
  created_at timestamptz not null default now()
);
create unique index if not exists bookings_slot on bookings (court_id, starts_at) where status <> 'cancelled';
create index if not exists bookings_venue_day on bookings (venue_id, starts_at);

create table if not exists spots (
  id uuid primary key default gen_random_uuid(),
  booking_id uuid not null references bookings on delete cascade,
  idx int not null,
  status text not null default 'free' check (status in ('free','pending','paid')),
  name text not null default '',
  phone text not null default '',
  spot_key uuid,                    -- secreto de quien tomó el lugar
  pending_until timestamptz,
  left_name text not null default '',
  refund_payment uuid,              -- pago a devolver cuando otro tome este lugar
  unique (booking_id, idx)
);

create table if not exists payments (
  id uuid primary key default gen_random_uuid(),
  venue_id uuid not null references venues on delete cascade,
  booking_id uuid not null references bookings on delete cascade,
  spot_key uuid not null,
  spots_n int not null default 1,
  amount int not null,              -- para el predio
  fee int not null,                 -- cargo de servicio (plataforma)
  status text not null default 'created' check (status in ('created','approved','rejected','refund_requested','refunded')),
  mode text not null check (mode in ('test','mp')),
  mp_preference_id text, mp_payment_id text,
  payer_name text not null default '',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists payments_booking on payments (booking_id);

create table if not exists blocks (
  id uuid primary key default gen_random_uuid(),
  venue_id uuid not null references venues on delete cascade,
  court_id uuid not null references courts on delete cascade,
  starts_at timestamptz not null,
  reason text not null default 'Mantenimiento',
  unique (court_id, starts_at)
);

create table if not exists waitlist (
  id uuid primary key default gen_random_uuid(),
  venue_id uuid not null references venues on delete cascade,
  court_id uuid not null references courts on delete cascade,
  starts_at timestamptz not null,
  name text not null, phone text not null,
  created_at timestamptz not null default now(),
  unique (court_id, starts_at, phone)
);

create table if not exists fixed_requests (
  id uuid primary key default gen_random_uuid(),
  venue_id uuid not null references venues on delete cascade,
  booking_id uuid references bookings on delete set null,
  court_id uuid not null references courts on delete cascade,
  dow int not null, minute int not null,
  name text not null, phone text not null default '',
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  created_at timestamptz not null default now()
);

create table if not exists events (
  id bigint generated always as identity primary key,
  venue_id uuid not null references venues on delete cascade,
  at timestamptz not null default now(),
  text text not null
);

-- ---------- Ayudas ----------
create or replace function tz() returns text language sql immutable as $$ select 'America/Argentina/Buenos_Aires'::text $$;

create or replace function is_admin(v uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from venue_admins where venue_id = v and user_id = auth.uid())
$$;

-- minuto del "día de juego" (00:00 cuenta como 1440 del día anterior)
create or replace function slot_minute(v venues, t timestamptz) returns int language sql stable as $$
  select case when m < v.open_from then m + 1440 else m end
  from (select (extract(hour from t at time zone tz()) * 60 + extract(minute from t at time zone tz()))::int as m) x
$$;

create or replace function slot_price(v venues, c courts, t timestamptz) returns int language sql stable as $$
  select case when slot_minute(v, t) >= v.night_from * 60 then c.price_night else c.price_day end
$$;

create or replace function round100(x numeric) returns int language sql immutable as $$ select (round(x / 100) * 100)::int $$;
create or replace function ceil100(x numeric) returns int language sql immutable as $$ select (ceil(x / 100) * 100)::int $$;

create or replace function log_event(v uuid, t text) returns void language sql security definer set search_path = public as $$
  insert into events (venue_id, text) values (v, t)
$$;

create or replace function hhmm(t timestamptz) returns text language sql stable as $$ select to_char(t at time zone tz(), 'DD/MM HH24:MI') $$;

-- libera reservas "en espera de pago" vencidas de un horario
create or replace function expire_holds(p_court uuid, p_starts timestamptz) returns void
language sql security definer set search_path = public as $$
  update bookings set status = 'cancelled', cancelled_at = now()
  where court_id = p_court and starts_at = p_starts and status = 'hold' and hold_until < now()
$$;

-- estado real de un lugar (un "pending" vencido cuenta como libre)
create or replace function spot_state(s spots) returns text language sql stable as $$
  select case when s.status = 'pending' and s.pending_until < now() then 'free' else s.status end
$$;

create or replace function booking_closed(b bookings) returns boolean language sql stable as $$
  select b.closed or (b.pay_cut is not null and b.pay_cut <= now())
$$;

-- ---------- Público: ver el predio y la disponibilidad ----------
create or replace function venue_public(p_slug text) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', v.id, 'slug', v.slug, 'name', v.name, 'area', v.area,
    'sena_pct', v.sena_pct, 'cancel_h', v.cancel_h, 'night_from', v.night_from, 'hold_min', v.hold_min,
    'pay_by_h', v.pay_by_h, 'open_from', v.open_from, 'open_to', v.open_to, 'slot_min', v.slot_min,
    'extras_price', v.extras_price, 'fee', v.fee, 'pay_mode', v.pay_mode, 'mp_connected', v.mp_connected,
    'courts', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'kind', c.kind,
        'price_day', c.price_day, 'price_night', c.price_night) order by c.sort, c.name)
      from courts c where c.venue_id = v.id and c.active), '[]'::jsonb))
  from venues v where v.slug = p_slug
$$;

create or replace function availability(p_slug text, p_date date) returns jsonb
language sql stable security definer set search_path = public as $$
  with v as (select * from venues where slug = p_slug),
  sl as (
    select c.id as court_id, ((p_date::timestamp + make_interval(mins => m)) at time zone tz()) as t
    from v, courts c, generate_series((select open_from from v), (select open_to from v), (select slot_min from v)) m
    where c.venue_id = v.id and c.active
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'court', sl.court_id, 't', sl.t,
    'state', case
      when sl.t < now() + interval '15 minutes' then 'past'
      when exists (select 1 from blocks b where b.court_id = sl.court_id and b.starts_at = sl.t) then 'blocked'
      when exists (select 1 from bookings b where b.court_id = sl.court_id and b.starts_at = sl.t
                   and (b.status = 'confirmed' or (b.status = 'hold' and b.hold_until >= now()))) then 'taken'
      else 'free' end,
    'price', (select slot_price(v, c, sl.t) from v, courts c where c.id = sl.court_id)
  ) order by sl.court_id, sl.t), '[]'::jsonb)
  from sl
$$;

-- ---------- Reservar (organizador) ----------
create or replace function create_booking(
  p_slug text, p_court uuid, p_starts timestamptz, p_name text, p_phone text,
  p_what text default 'total', p_who text default 'split', p_players int default 10,
  p_extras boolean default false, p_fixed boolean default false
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v venues; c courts; b bookings; m int; tot int; sn int; base int; n int; sh int; k uuid := gen_random_uuid();
begin
  select * into v from venues where slug = p_slug;
  if not found then raise exception 'venue_not_found'; end if;
  select * into c from courts where id = p_court and venue_id = v.id and active;
  if not found then raise exception 'court_not_found'; end if;
  p_name := btrim(coalesce(p_name, '')); p_phone := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  if length(p_name) < 3 then raise exception 'name_required'; end if;
  if length(p_phone) < 10 then raise exception 'phone_required'; end if;
  if p_what not in ('sena','total') or p_who not in ('split','solo') then raise exception 'bad_option'; end if;
  m := slot_minute(v, p_starts);
  if m < v.open_from or m > v.open_to or (m - v.open_from) % v.slot_min <> 0
     or extract(second from p_starts) <> 0 then raise exception 'bad_time'; end if;
  if p_starts < now() + interval '15 minutes' then raise exception 'too_late'; end if;
  if p_starts > now() + interval '15 days' then raise exception 'too_far'; end if;
  if exists (select 1 from blocks where court_id = c.id and starts_at = p_starts) then raise exception 'blocked'; end if;
  perform expire_holds(c.id, p_starts);
  if exists (select 1 from bookings where court_id = c.id and starts_at = p_starts and status <> 'cancelled') then
    raise exception 'taken';
  end if;

  tot := slot_price(v, c, p_starts);
  sn := round100(tot * v.sena_pct / 100.0);
  base := case when p_what = 'total' then tot else sn end;
  n := case when p_who = 'split' then greatest(2, least(30, coalesce(p_players, 2))) else 1 end;
  sh := ceil100(base::numeric / n);

  insert into bookings (venue_id, court_id, starts_at, status, hold_until, org_name, org_phone, pay_what, pay_who,
                        players, total, sena, share, extras, pay_cut, fixed_req)
  values (v.id, c.id, p_starts, 'hold', now() + make_interval(mins => v.hold_min), left(p_name, 60), p_phone, p_what, p_who,
          n, tot, sn, sh, case when p_extras then v.extras_price else 0 end,
          least(p_starts, greatest(p_starts - make_interval(hours => v.pay_by_h), now() + interval '1 hour')), p_fixed)
  returning * into b;

  insert into spots (booking_id, idx, status, name, phone, spot_key, pending_until)
  select b.id, i, case when i = 1 then 'pending' else 'free' end,
         case when i = 1 then b.org_name else '' end, case when i = 1 then p_phone else '' end,
         case when i = 1 then k end, case when i = 1 then b.hold_until end
  from generate_series(1, n) i;

  if p_fixed then
    insert into fixed_requests (venue_id, booking_id, court_id, dow, minute, name, phone)
    values (v.id, b.id, c.id, extract(dow from p_starts at time zone tz())::int, m, b.org_name, p_phone);
  end if;

  return jsonb_build_object('booking_id', b.id, 'org_key', b.org_key, 'match_token', b.match_token,
    'spot_key', k, 'share', sh, 'fee', v.fee, 'players', n, 'hold_until', b.hold_until);
end $$;

-- ---------- Pagar ----------
-- Prepara el pago de un lugar (o de varios, si el organizador cubre a los que faltan).
create or replace function begin_payment(p_spot_key uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s spots; b bookings; v venues; n int; p payments;
begin
  select * into s from spots where spot_key = p_spot_key and status = 'pending' limit 1;
  if not found or s.pending_until < now() then raise exception 'spot_expired'; end if;
  select * into b from bookings where id = s.booking_id;
  if b.status = 'cancelled' then raise exception 'booking_cancelled'; end if;
  if b.status = 'confirmed' and booking_closed(b) then raise exception 'closed'; end if;
  select * into v from venues where id = b.venue_id;
  select count(*) into n from spots where booking_id = b.id and spot_key = p_spot_key and status = 'pending';
  insert into payments (venue_id, booking_id, spot_key, spots_n, amount, fee, mode, payer_name)
  values (v.id, b.id, p_spot_key, n, b.share * n, v.fee, v.pay_mode, s.name)
  returning * into p;
  return jsonb_build_object('payment_id', p.id, 'amount', p.amount, 'fee', p.fee, 'mode', p.mode);
end $$;

-- Aplica un pago aprobado. Solo lo llama el servidor (webhook de Mercado Pago) o el modo prueba.
create or replace function apply_payment(p_payment uuid, p_mp_id text default null) returns text
language plpgsql security definer set search_path = public as $$
declare p payments; b bookings; ok_n int; nm text;
begin
  select * into p from payments where id = p_payment for update;
  if not found then return 'not_found'; end if;
  if p.status <> 'created' then return p.status; end if;
  select * into b from bookings where id = p.booking_id for update;
  update payments set mp_payment_id = coalesce(p_mp_id, mp_payment_id), updated_at = now() where id = p.id;

  -- ¿siguen reservados esos lugares para quien pagó?
  select count(*) into ok_n from spots where booking_id = b.id and spot_key = p.spot_key and status = 'pending';
  if b.status = 'cancelled' or ok_n <> p.spots_n then
    update payments set status = 'refund_requested', updated_at = now() where id = p.id;
    perform log_event(b.venue_id, 'Pago llegado tarde de ' || p.payer_name || ': se devuelve');
    return 'refund_requested';
  end if;

  update payments set status = 'approved', updated_at = now() where id = p.id;
  -- si alguien se había bajado de ese lugar, ahora se le devuelve
  update payments set status = 'refund_requested', updated_at = now()
   where id in (select refund_payment from spots where booking_id = b.id and spot_key = p.spot_key and refund_payment is not null)
     and status = 'approved';
  update spots set status = 'paid', pending_until = null, left_name = '', refund_payment = null
   where booking_id = b.id and spot_key = p.spot_key;
  if b.status = 'hold' then
    update bookings set status = 'confirmed', hold_until = null where id = b.id;
    perform log_event(b.venue_id, 'Nueva reserva · ' || (select name from courts where id = b.court_id) || ' · ' || hhmm(b.starts_at) || ' · ' || b.org_name);
  else
    select name into nm from spots where booking_id = b.id and spot_key = p.spot_key limit 1;
    perform log_event(b.venue_id, nm || ' pagó su lugar · ' || hhmm(b.starts_at) || ' · ' ||
      (select count(*) from spots where booking_id = b.id and status = 'paid') || '/' || b.players);
  end if;
  return 'approved';
end $$;

-- Modo prueba: confirma el pago sin Mercado Pago (solo si el predio está en modo prueba).
create or replace function confirm_test_payment(p_payment uuid) returns text
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from payments where id = p_payment and mode = 'test') then raise exception 'not_test'; end if;
  return apply_payment(p_payment, null);
end $$;

-- ---------- Link del partido ----------
create or replace function match_info(p_token text) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'token', b.match_token, 'venue', v.name, 'venue_slug', v.slug, 'court', c.name, 'kind', c.kind,
    'starts_at', b.starts_at, 'status', b.status, 'org', split_part(b.org_name, ' ', 1),
    'players', b.players, 'share', b.share, 'fee', v.fee, 'pay_what', b.pay_what, 'pay_who', b.pay_who,
    'pay_cut', b.pay_cut, 'closed', booking_closed(b), 'mode', v.pay_mode,
    'spots', (select jsonb_agg(jsonb_build_object('idx', s.idx, 'state', spot_state(s),
        'name', case when spot_state(s) = 'free' then '' else s.name end,
        'left', case when spot_state(s) = 'free' then s.left_name else '' end) order by s.idx)
      from spots s where s.booking_id = b.id))
  from bookings b join venues v on v.id = b.venue_id join courts c on c.id = b.court_id
  where b.match_token = p_token and b.status <> 'cancelled'
$$;

create or replace function take_spot(p_token text, p_idx int, p_name text, p_phone text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b bookings; s spots; k uuid := gen_random_uuid(); v venues;
begin
  select * into b from bookings where match_token = p_token for update;
  if not found or b.status = 'cancelled' then raise exception 'not_found'; end if;
  if b.status <> 'confirmed' then raise exception 'not_ready'; end if;
  if booking_closed(b) then raise exception 'closed'; end if;
  p_name := btrim(coalesce(p_name, ''));
  if length(p_name) < 3 then raise exception 'name_required'; end if;
  select * into s from spots where booking_id = b.id and idx = p_idx for update;
  if not found then raise exception 'no_spot'; end if;
  if spot_state(s) <> 'free' then raise exception 'spot_taken'; end if;
  update spots set status = 'pending', name = left(p_name, 60), phone = regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'),
                   spot_key = k, pending_until = now() + interval '10 minutes'
   where id = s.id;
  select * into v from venues where id = b.venue_id;
  return jsonb_build_object('spot_key', k, 'amount', b.share, 'fee', v.fee);
end $$;

-- Me bajo: el lugar queda libre; la plata se devuelve cuando otro lo toma.
create or replace function drop_spot(p_spot_key uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s spots; b bookings; pay uuid; n int;
begin
  select count(*) into n from spots where spot_key = p_spot_key and status = 'paid';
  if n <> 1 then raise exception 'cannot_drop'; end if;
  select * into s from spots where spot_key = p_spot_key and status = 'paid';
  select * into b from bookings where id = s.booking_id for update;
  if s.idx = 1 then raise exception 'organizer_cannot_drop'; end if;
  if b.status <> 'confirmed' or booking_closed(b) then raise exception 'closed'; end if;
  select id into pay from payments where booking_id = b.id and spot_key = p_spot_key and status = 'approved'
   order by created_at desc limit 1;
  update spots set status = 'free', left_name = s.name, name = '', phone = '', spot_key = null, refund_payment = pay
   where id = s.id;
  perform log_event(b.venue_id, s.name || ' se bajó del partido de ' || b.org_name || ' · ' || hhmm(b.starts_at) || ' · queda un lugar libre');
  return jsonb_build_object('ok', true);
end $$;

-- ---------- Organizador ----------
create or replace function my_bookings(p_keys uuid[]) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'org_key', b.org_key, 'token', b.match_token, 'court', c.name, 'kind', c.kind, 'starts_at', b.starts_at,
    'status', b.status, 'hold_until', b.hold_until, 'players', b.players, 'share', b.share, 'total', b.total,
    'sena', b.sena, 'pay_what', b.pay_what, 'pay_who', b.pay_who, 'extras', b.extras, 'pay_cut', b.pay_cut,
    'closed', booking_closed(b), 'fixed_req', b.fixed_req,
    'fixed', exists (select 1 from fixed_requests f where f.booking_id = b.id and f.status = 'approved'),
    'paid_online', coalesce((select sum(amount) from payments p where p.booking_id = b.id and p.status = 'approved'), 0),
    'spots', (select jsonb_agg(jsonb_build_object('idx', s.idx, 'state', spot_state(s), 'name', s.name, 'left', s.left_name) order by s.idx)
              from spots s where s.booking_id = b.id)
  ) order by b.starts_at), '[]'::jsonb)
  from bookings b join courts c on c.id = b.court_id
  where b.org_key = any(p_keys) and b.status <> 'cancelled' and b.starts_at > now() - interval '3 hours'
$$;

-- El organizador paga lo que falta (todos los lugares libres de una).
create or replace function cover_rest(p_org_key uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b bookings; k uuid := gen_random_uuid(); n int;
begin
  select * into b from bookings where org_key = p_org_key for update;
  if not found or b.status <> 'confirmed' then raise exception 'not_found'; end if;
  if booking_closed(b) then raise exception 'closed'; end if;
  update spots set status = 'pending', name = b.org_name || ' (cubre)', spot_key = k, pending_until = now() + interval '10 minutes'
   where booking_id = b.id and spot_state(spots) = 'free';
  get diagnostics n = row_count;
  if n = 0 then raise exception 'nothing_to_cover'; end if;
  return jsonb_build_object('spot_key', k, 'spots', n);
end $$;

create or replace function cancel_booking(p_org_key uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b bookings; v venues; refund boolean; w int;
begin
  select * into b from bookings where org_key = p_org_key for update;
  if not found or b.status = 'cancelled' then raise exception 'not_found'; end if;
  select * into v from venues where id = b.venue_id;
  refund := b.status = 'hold' or b.starts_at - now() >= make_interval(hours => v.cancel_h);
  update bookings set status = 'cancelled', cancelled_at = now() where id = b.id;
  if refund then
    update payments set status = 'refund_requested', updated_at = now() where booking_id = b.id and status = 'approved';
  end if;
  select count(*) into w from waitlist where court_id = b.court_id and starts_at = b.starts_at;
  if b.status = 'confirmed' then
    perform log_event(b.venue_id, 'Cancelación · ' || b.org_name || ' · ' || hhmm(b.starts_at) ||
      case when refund then ' · se devuelve lo pagado' else ' · la seña queda para el predio' end ||
      case when w > 0 then ' · ' || w || ' en lista de espera' else '' end);
  end if;
  return jsonb_build_object('refund', refund, 'waitlist', w);
end $$;

create or replace function join_waitlist(p_slug text, p_court uuid, p_starts timestamptz, p_name text, p_phone text) returns boolean
language plpgsql security definer set search_path = public as $$
declare v venues;
begin
  select * into v from venues where slug = p_slug;
  if not found or not exists (select 1 from courts where id = p_court and venue_id = v.id) then raise exception 'not_found'; end if;
  if length(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g')) < 10 then raise exception 'phone_required'; end if;
  insert into waitlist (venue_id, court_id, starts_at, name, phone)
  values (v.id, p_court, p_starts, left(btrim(p_name), 60), regexp_replace(p_phone, '\D', '', 'g'))
  on conflict do nothing;
  return true;
end $$;

-- ---------- Administración del predio ----------
create or replace function claim_admin(p_slug text, p_code text) returns uuid
language plpgsql security definer set search_path = public as $$
declare v venues;
begin
  if auth.uid() is null then raise exception 'login_required'; end if;
  select * into v from venues where slug = p_slug;
  if not found then raise exception 'not_found'; end if;
  if upper(btrim(coalesce(p_code, ''))) <> upper(v.admin_code) then raise exception 'bad_code'; end if;
  insert into venue_admins (venue_id, user_id) values (v.id, auth.uid()) on conflict do nothing;
  return v.id;
end $$;

create or replace function admin_day(p_venue uuid, p_date date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r jsonb; v venues;
begin
  if not is_admin(p_venue) then raise exception 'not_admin'; end if;
  select * into v from venues where id = p_venue;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', b.id, 'court', b.court_id, 'starts_at', b.starts_at, 'status', b.status, 'source', b.source,
    'name', b.org_name, 'phone', b.org_phone, 'players', b.players, 'share', b.share, 'total', b.total + b.extras,
    'pay_what', b.pay_what, 'pay_who', b.pay_who, 'note', b.admin_note, 'offline', b.offline_paid,
    'paid_venue', b.paid_venue, 'no_show', b.no_show, 'closed', booking_closed(b),
    'online', coalesce((select sum(amount) from payments p where p.booking_id = b.id and p.status = 'approved'), 0),
    'spots', (select jsonb_agg(jsonb_build_object('idx', s.idx, 'state', spot_state(s), 'name', s.name) order by s.idx)
              from spots s where s.booking_id = b.id)
  ) order by b.starts_at), '[]'::jsonb) into r
  from bookings b
  where b.venue_id = p_venue and b.status <> 'cancelled'
    and not (b.status = 'hold' and b.hold_until < now())
    and b.starts_at >= ((p_date::timestamp + make_interval(mins => v.open_from)) at time zone tz())
    and b.starts_at <= ((p_date::timestamp + make_interval(mins => v.open_to)) at time zone tz());
  return jsonb_build_object('bookings', r,
    'blocks', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'court', court_id, 'starts_at', starts_at, 'reason', reason)), '[]'::jsonb)
               from blocks where venue_id = p_venue
                 and starts_at >= ((p_date::timestamp + make_interval(mins => v.open_from)) at time zone tz())
                 and starts_at <= ((p_date::timestamp + make_interval(mins => v.open_to)) at time zone tz())),
    'waitlist', (select count(*) from waitlist where venue_id = p_venue and starts_at > now()));
end $$;

create or replace function admin_book(p_venue uuid, p_court uuid, p_starts timestamptz, p_name text, p_phone text, p_how text) returns uuid
language plpgsql security definer set search_path = public as $$
declare v venues; c courts; tot int; sn int; new_id uuid;
begin
  if not is_admin(p_venue) then raise exception 'not_admin'; end if;
  select * into v from venues where id = p_venue;
  select * into c from courts where id = p_court and venue_id = p_venue;
  if not found then raise exception 'court_not_found'; end if;
  if length(btrim(coalesce(p_name, ''))) < 2 then raise exception 'name_required'; end if;
  perform expire_holds(c.id, p_starts);
  if exists (select 1 from bookings where court_id = c.id and starts_at = p_starts and status <> 'cancelled')
     or exists (select 1 from blocks where court_id = c.id and starts_at = p_starts) then raise exception 'taken'; end if;
  tot := slot_price(v, c, p_starts); sn := round100(tot * v.sena_pct / 100.0);
  insert into bookings (venue_id, court_id, starts_at, status, source, org_name, org_phone, pay_what, pay_who, players,
                        total, sena, share, offline_paid, admin_note, paid_venue)
  values (p_venue, c.id, p_starts, 'confirmed', 'admin', left(btrim(p_name), 60), coalesce(p_phone, ''), 'sena', 'solo', 1,
          tot, sn, 0, case p_how when 'all' then tot when 'none' then 0 else sn end,
          case p_how when 'cash' then 'Seña en efectivo' when 'transfer' then 'Seña por transferencia' when 'all' then 'Pagó todo' else 'Sin seña' end,
          p_how = 'all')
  returning bookings.id into new_id;
  perform log_event(p_venue, 'Reserva por teléfono · ' || c.name || ' · ' || hhmm(p_starts) || ' · ' || btrim(p_name));
  return new_id;
end $$;

create or replace function admin_mark(p_booking uuid, p_action text) returns void
language plpgsql security definer set search_path = public as $$
declare b bookings;
begin
  select * into b from bookings where id = p_booking;
  if not found or not is_admin(b.venue_id) then raise exception 'not_admin'; end if;
  if p_action = 'paid_venue' then
    update bookings set paid_venue = true where id = b.id;
    perform log_event(b.venue_id, 'Cobrado en el predio · ' || b.org_name || ' · ' || hhmm(b.starts_at));
  elsif p_action = 'no_show' then
    update bookings set no_show = true where id = b.id;
    perform log_event(b.venue_id, b.org_name || ' no vino · ' || hhmm(b.starts_at));
  elsif p_action = 'cancel' then
    update bookings set status = 'cancelled', cancelled_at = now() where id = b.id;
    update payments set status = 'refund_requested', updated_at = now() where booking_id = b.id and status = 'approved';
    perform log_event(b.venue_id, 'El predio canceló el turno de ' || b.org_name || ' · ' || hhmm(b.starts_at) || ' · se devuelve lo pagado');
  elsif p_action = 'close' then
    update bookings set closed = true where id = b.id;
  else raise exception 'bad_action'; end if;
end $$;

create or replace function admin_block(p_venue uuid, p_court uuid, p_starts timestamptz, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin(p_venue) then raise exception 'not_admin'; end if;
  if not exists (select 1 from courts where id = p_court and venue_id = p_venue) then raise exception 'court_not_found'; end if;
  insert into blocks (venue_id, court_id, starts_at, reason) values (p_venue, p_court, p_starts, left(coalesce(p_reason, 'Mantenimiento'), 40))
  on conflict (court_id, starts_at) do update set reason = excluded.reason;
  perform log_event(p_venue, 'Horario bloqueado (' || p_reason || ') · ' || hhmm(p_starts));
end $$;

create or replace function admin_unblock(p_block uuid) returns void
language plpgsql security definer set search_path = public as $$
declare bl blocks;
begin
  select * into bl from blocks where id = p_block;
  if not found or not is_admin(bl.venue_id) then raise exception 'not_admin'; end if;
  delete from blocks where id = p_block;
end $$;

create or replace function admin_settings(p_venue uuid, p jsonb) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin(p_venue) then raise exception 'not_admin'; end if;
  update venues set
    sena_pct = coalesce((p->>'sena_pct')::int, sena_pct),
    cancel_h = coalesce((p->>'cancel_h')::int, cancel_h),
    night_from = coalesce((p->>'night_from')::int, night_from),
    hold_min = coalesce((p->>'hold_min')::int, hold_min),
    pay_by_h = coalesce((p->>'pay_by_h')::int, pay_by_h),
    extras_price = coalesce((p->>'extras_price')::int, extras_price)
  where id = p_venue;     -- el cargo de servicio (fee) y el modo de pago no se tocan desde acá
end $$;

create or replace function admin_court_price(p_court uuid, p_day int, p_night int) returns void
language plpgsql security definer set search_path = public as $$
declare c courts;
begin
  select * into c from courts where id = p_court;
  if not found or not is_admin(c.venue_id) then raise exception 'not_admin'; end if;
  update courts set price_day = greatest(0, p_day), price_night = greatest(0, p_night) where id = p_court;
end $$;

create or replace function admin_fixed_set(p_id uuid, p_status text) returns void
language plpgsql security definer set search_path = public as $$
declare f fixed_requests;
begin
  select * into f from fixed_requests where id = p_id;
  if not found or not is_admin(f.venue_id) then raise exception 'not_admin'; end if;
  if p_status not in ('approved','rejected') then raise exception 'bad_status'; end if;
  update fixed_requests set status = p_status where id = p_id;
  perform log_event(f.venue_id, case when p_status = 'approved' then 'Aprobado' else 'Rechazado' end || ' turno fijo de ' || f.name);
end $$;

-- Prepara la conexión con Mercado Pago (devuelve el "state" para el link de autorización).
create or replace function start_mp_connect(p_venue uuid) returns text
language plpgsql security definer set search_path = public as $$
declare st text := replace(gen_random_uuid()::text, '-', '');
begin
  if not is_admin(p_venue) then raise exception 'not_admin'; end if;
  insert into venue_secrets (venue_id, oauth_state) values (p_venue, st)
  on conflict (venue_id) do update set oauth_state = excluded.oauth_state, updated_at = now();
  return st;
end $$;

-- ---------- Seguridad (RLS) ----------
alter table venues enable row level security;
alter table venue_secrets enable row level security;     -- sin políticas: nadie la lee desde la web
alter table venue_admins enable row level security;
alter table courts enable row level security;
alter table bookings enable row level security;
alter table spots enable row level security;
alter table payments enable row level security;
alter table blocks enable row level security;
alter table waitlist enable row level security;
alter table fixed_requests enable row level security;
alter table events enable row level security;

drop policy if exists adm_venues on venues;            create policy adm_venues on venues for select using (is_admin(id));
drop policy if exists adm_admins on venue_admins;      create policy adm_admins on venue_admins for select using (user_id = auth.uid());
drop policy if exists adm_courts on courts;            create policy adm_courts on courts for select using (is_admin(venue_id));
drop policy if exists adm_bookings on bookings;        create policy adm_bookings on bookings for select using (is_admin(venue_id));
drop policy if exists adm_spots on spots;              create policy adm_spots on spots for select using (exists (select 1 from bookings b where b.id = booking_id and is_admin(b.venue_id)));
drop policy if exists adm_payments on payments;        create policy adm_payments on payments for select using (is_admin(venue_id));
drop policy if exists adm_blocks on blocks;            create policy adm_blocks on blocks for select using (is_admin(venue_id));
drop policy if exists adm_waitlist on waitlist;        create policy adm_waitlist on waitlist for select using (is_admin(venue_id));
drop policy if exists adm_fixed on fixed_requests;     create policy adm_fixed on fixed_requests for select using (is_admin(venue_id));
drop policy if exists adm_events on events;            create policy adm_events on events for select using (is_admin(venue_id));

-- Las funciones internas no se pueden llamar desde la web.
revoke all on function apply_payment(uuid, text) from public;
revoke all on function apply_payment(uuid, text) from anon, authenticated;
grant execute on function apply_payment(uuid, text) to service_role;
revoke all on function log_event(uuid, text) from public;
revoke all on function log_event(uuid, text) from anon, authenticated;
revoke all on function expire_holds(uuid, timestamptz) from public;
revoke all on function expire_holds(uuid, timestamptz) from anon, authenticated;

-- Tiempo real para el panel del predio
do $$ begin
  begin alter publication supabase_realtime add table bookings; exception when others then null; end;
  begin alter publication supabase_realtime add table spots; exception when others then null; end;
  begin alter publication supabase_realtime add table events; exception when others then null; end;
end $$;

-- ---------- Datos iniciales: predio de ejemplo ----------
insert into venues (slug, name, area, admin_code) values ('potrero-norte', 'Potrero Norte', 'Munro, Vicente López', 'FUTBOL2026')
on conflict (slug) do nothing;
insert into courts (venue_id, name, kind, price_day, price_night, sort)
select v.id, x.name, x.kind, x.pd, x.pn, x.sort
from venues v, (values ('Cancha 1','f5',70000,95000,1), ('Cancha 2','f5',70000,95000,2), ('Cancha 3 (techada)','f5',70000,95000,3),
                       ('Cancha 4','f8',120000,160000,4), ('Cancha 5','f8',120000,160000,5)) as x(name, kind, pd, pn, sort)
where v.slug = 'potrero-norte' and not exists (select 1 from courts c where c.venue_id = v.id);

create or replace function schema_version() returns int language sql immutable as $$ select 1 $$;

-- ---------- Endurecimiento ----------
-- Las funciones del dueño solo para usuarios con sesión iniciada (además chequean is_admin adentro).
do $$ declare f text; begin
  foreach f in array array['admin_block(uuid,uuid,timestamptz,text)','admin_book(uuid,uuid,timestamptz,text,text,text)',
    'admin_court_price(uuid,int,int)','admin_day(uuid,date)','admin_fixed_set(uuid,text)','admin_mark(uuid,text)',
    'admin_settings(uuid,jsonb)','admin_unblock(uuid)','claim_admin(text,text)','start_mp_connect(uuid)'] loop
    execute 'revoke all on function ' || f || ' from public, anon';
    execute 'grant execute on function ' || f || ' to authenticated';
  end loop;
  foreach f in array array['tz()','slot_minute(venues,timestamptz)','slot_price(venues,courts,timestamptz)','round100(numeric)',
    'ceil100(numeric)','hhmm(timestamptz)','spot_state(spots)','booking_closed(bookings)','schema_version()'] loop
    execute 'alter function ' || f || ' set search_path = public';
  end loop;
end $$;
