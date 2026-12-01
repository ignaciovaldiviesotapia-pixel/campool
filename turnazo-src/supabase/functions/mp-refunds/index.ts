// Procesa las devoluciones pendientes (alguien se bajó y otro tomó su lugar, o se canceló a tiempo).
// La llama la página después de cancelar o bajarse, y también el webhook. Es segura de llamar varias veces.
import { json, cors, processRefunds } from '../_shared/mp.ts';

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  return json({ processed: await processRefunds() });
});
