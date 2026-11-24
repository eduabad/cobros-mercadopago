import { avisarRevisiones } from "@cobros/abonos/revisiones";
import { reintentarDevoluciones } from "@cobros/devoluciones";
import { procesarPedidos } from "@cobros/pedidos";
import { baseDelServidor } from "../../../../lib/base";
import { cuenta, esLaTarea } from "../../../../lib/cobros";

/**
 * App de ejemplo · la tarea de cada 5 minutos: hace los pedidos pendientes a Mercado Pago (de a uno, en orden, con un
 * solo proceso a la vez), avisa los pagos para revisar y reintenta las devoluciones que siguen pedidas. La llama Vercel Cron (GET) o pg_cron con pg_net (POST), con
 * `Authorization: Bearer <CRON_SECRET>`.
 */
export const dynamic = "force-dynamic";

async function tarea(request: Request): Promise<Response> {
  if (!esLaTarea(request)) return new Response(null, { status: 401 });
  const db = baseDelServidor();
  const pedidos = await procesarPedidos({
    db,
    debitoDe: (c) => cuenta(c).debito,
  });
  const revisiones = await avisarRevisiones(db, async (r) => {
    // Le tiene que llegar a una persona (quien administra): acá, a la tabla de avisos de la app. Si falla, tira: la
    // revisión se suelta y sale de nuevo en la vuelta siguiente.
    const { error } = await baseDelServidor("mi_app").rpc("avisar", {
      p_que: "pago_para_revisar",
      p_dato: { pago: r.pago_id, motivo: r.motivo, monto: r.monto, cuenta: r.cuenta },
    });
    if (error) throw new Error(error.message);
  });
  const devoluciones = await reintentarDevoluciones({ db, devolver: cuenta("principal").devolver });
  const ok = !pedidos.errorDeBase && !revisiones.errorDeBase && !devoluciones.errorDeBase;
  return Response.json({ pedidos, revisiones, devoluciones }, { status: ok ? 200 : 500 });
}

export const GET = tarea;
export const POST = tarea;
