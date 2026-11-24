import { aplicarCambioDePrecio } from "@cobros/abonos/servicio";
import { baseDelServidor } from "../../../../lib/base";
import { cuenta, esLaTarea } from "../../../../lib/cobros";

/**
 * App de ejemplo · la tarea diaria (obligatoria; la llama pg_cron con pg_net o Vercel Cron): vence las páginas de pago
 * viejas y repone las cancelaciones de débitos fallidas (función propia de la app, `mi_app.tarea_diaria`) y, para el
 * plan, anula las páginas con un precio viejo y pide cambiar el monto de los débitos (si el precio no cambió, nada).
 */
export const dynamic = "force-dynamic";

async function tarea(request: Request): Promise<Response> {
  if (!esLaTarea(request)) return new Response(null, { status: 401 });
  const diaria = await baseDelServidor("mi_app").rpc("tarea_diaria", {});
  if (diaria.error) return new Response(null, { status: 500 });
  const precio = await aplicarCambioDePrecio(
    { db: baseDelServidor(), medio: cuenta("principal").medio },
    { plan: "mensual" },
  );
  return Response.json({ diaria: diaria.data, precio });
}

export const GET = tarea;
export const POST = tarea;
