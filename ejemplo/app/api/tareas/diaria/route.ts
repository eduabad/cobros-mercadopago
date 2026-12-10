import { aplicarCambioDePrecio } from "@cobros/abonos/servicio";
import { revisarDebitos } from "@cobros/revision-de-debitos";
import { baseDelServidor } from "../../../../lib/base";
import { cuenta, esLaTarea } from "../../../../lib/cobros";

/**
 * App de ejemplo · la tarea diaria (obligatoria; la llama pg_cron con pg_net o Vercel Cron): vence las páginas de pago
 * viejas y repone las cancelaciones de débitos fallidas (función propia de la app, `mi_app.tarea_diaria`); para el
 * plan, anula las páginas con un precio viejo y pide cambiar el monto de los débitos (si el precio no cambió, nada); y
 * revisa los débitos con Mercado Pago (base/008): las cuotas y los cambios cuyo aviso no llegó.
 */
export const dynamic = "force-dynamic";
export const maxDuration = 60;

async function tarea(request: Request): Promise<Response> {
  if (!esLaTarea(request)) return new Response(null, { status: 401 });
  const diaria = await baseDelServidor("mi_app").rpc("tarea_diaria", {});
  if (diaria.error) return new Response(null, { status: 500 });
  const piezas = cuenta("principal");
  const precio = await aplicarCambioDePrecio(
    { db: baseDelServidor(), medio: piezas.medio },
    { plan: "mensual" },
  );
  const debitos = await revisarDebitos({
    db: baseDelServidor(),
    debito: piezas.debito,
  });
  return Response.json(
    { diaria: diaria.data, precio, debitos },
    { status: debitos.errorDeBase ? 500 : 200 },
  );
}

export const GET = tarea;
export const POST = tarea;
