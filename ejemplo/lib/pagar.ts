import "server-only";
import { crearPaginaDePago, type ResultadoPagina } from "@cobros/servicio";
import type { BaseDeServidor, MedioDePago } from "@cobros/tipos";

/**
 * App de ejemplo · "Pagar" una cosa. `comoLaPersona` es la base con la sesión de quien paga (su función
 * `mi_app.pagar_cosa` controla que la cosa sea suya y abre el pago); después el servidor crea la página de Mercado Pago
 * con la credencial de la cuenta y la guarda. Devuelve la dirección de la página.
 */
export async function pagarCosa(
  deps: {
    comoLaPersona: BaseDeServidor;
    db: BaseDeServidor;
    medio: MedioDePago;
  },
  cosaId: string,
  sitio: string,
): Promise<ResultadoPagina | { ok: false; error: "cosa" }> {
  const r = await deps.comoLaPersona.rpc("pagar_cosa", { p_cosa: cosaId });
  if (r.error || !r.data || typeof r.data !== "object")
    return { ok: false, error: "cosa" };
  const p = r.data as {
    id: string;
    monto: number | string;
    concepto: string;
    pagina_url: string | null;
    reemplazado_mp_order_id: string | null;
  };
  return crearPaginaDePago(
    { db: deps.db, medio: deps.medio },
    {
      pago: p.id,
      monto: Number(p.monto),
      concepto: p.concepto,
      titulo: p.concepto,
      paginaUrl: p.pagina_url,
      reemplazadoMpOrderId: p.reemplazado_mp_order_id,
      horas: 2,
      vueltas: {
        aprobado: `${sitio}/pagar/vuelta`,
        rechazado: `${sitio}/pagar/vuelta`,
        pendiente: `${sitio}/pagar/vuelta`,
      },
    },
  );
}
