import { recibirAvisoMercadoPago } from "@cobros/mercado-pago/aviso";
import { baseDelServidor } from "../../../lib/base";
import { cuenta, limiteEnMemoria } from "../../../lib/cobros";

/**
 * App de ejemplo · avisos de Mercado Pago de la cuenta "principal". Esta dirección se carga en el panel de Mercado Pago
 * (Webhooks) con los eventos "Order" y "Planes y suscripciones". Toda la lógica vive en el paquete: firma, consulta con
 * la credencial de la cuenta, aplicar lo consultado y contestar 500 si algo falla (Mercado Pago reintenta).
 */
export const dynamic = "force-dynamic";

export async function POST(request: Request): Promise<Response> {
  let piezas;
  try {
    piezas = cuenta("principal");
  } catch {
    return new Response(null, { status: 503 });
  }
  return recibirAvisoMercadoPago(request, {
    db: baseDelServidor(),
    medio: piezas.medio,
    debito: piezas.debito,
    claveAvisos: piezas.cuenta.claveAvisos,
    limite: limiteEnMemoria,
    // En Vercel, x-real-ip la pone Vercel; el primer valor de x-forwarded-for lo puede inventar quien llama.
    ip: request.headers.get("x-real-ip") ?? "desconocida",
  });
}
