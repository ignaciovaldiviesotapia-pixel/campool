# Turnazo — turnos de canchas con pago dividido

Web: https://campool2026.netlify.app/turnazo/  ·  Demo con datos de ejemplo: https://campool2026.netlify.app/turnazo/demo.html

## Piezas
- `supabase/schema.sql`: tablas, reglas de seguridad (RLS) y funciones. Se puede correr varias veces.
- `supabase/functions/`: Edge Functions de Mercado Pago (mp-checkout, mp-webhook, mp-oauth, mp-refunds).
- `src/app.html` + `src/style.part`: la página real. `src/demo.html`: la demo. `python3 build.py` arma `index.html` y `demo.html`.
- `test/test.mjs`: 63 pruebas de la base con PGlite (`cd test && npm i && node test.mjs`).

## Proyecto Supabase
- Proyecto "Turnazo" (sa-east-1), ref `ewxwjgktaelglxatdzje`.
- Secretos de las funciones (se cargan en Supabase → Edge Functions → Secrets, nunca en el código):
  `SITE_URL`, `MP_CLIENT_ID`, `MP_CLIENT_SECRET`, `MP_WEBHOOK_SECRET`.

## Cómo cobra
- Cada pago = parte del jugador (va al predio) + cargo de servicio (`venues.fee`, va a la cuenta dueña de la aplicación de Mercado Pago vía `marketplace_fee`).
- Mientras el predio no conecte Mercado Pago, funciona en modo prueba (pagos simulados).
