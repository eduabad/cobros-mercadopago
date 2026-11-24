import type {
  EstadoDebito,
  EstadoPago,
  ResultadoCuota,
  ResultadoDebito,
  ResultadoDelMedio,
} from "../tipos";

/**
 * Paquete de cobro · traduce lo consultado a Mercado Pago a los estados de la base del paquete (castellano).
 * Adaptado del módulo de origen (LEEME) (`src/lib/cobros/mercado-pago/estados.ts`): la traducción de la order es la misma; se suman
 * el débito automático (preapproval) y sus cuotas (authorized payments), comprobados con la cuenta de prueba el
 * 21/11/2026 (docs/plan-fase-1/fase-0/INFORME-COBRO.md).
 *
 * Order (API de Orders):
 *   processed → aprobado (detalle refunded → devuelto; partially_refunded → sigue aprobado, devolución parcial)
 *   created, processing, action_required → pendiente (action_required = rechazado con la order abierta para reintentar)
 *   failed → rechazado · canceled/expired → rechazado si hubo un intento de pago, si no vencido
 *   refunded → devuelto · charged_back → contracargo · otro → pendiente
 * Débito (preapproval): authorized → activo · paused → pausado · cancelled → cancelado · pending → null (sin autorizar)
 * Cuota (authorized payment): payment.status approved → aprobado; rejected/cancelled → rechazado; refunded → devuelto;
 *   charged_back → contracargo; sin pago o in_process/pending → null (nada que aplicar todavía).
 * Solo se toman estados, montos, moneda, referencia, ids y fechas: nada de la tarjeta ni del pagador.
 */

export type OrderConsultada = {
  id?: string;
  status?: string;
  status_detail?: string;
  total_amount?: string;
  currency?: string;
  external_reference?: string;
  last_updated_date?: string;
  transactions?: { payments?: { id?: string; status?: string }[] };
};

export function estadoDeOrder(o: OrderConsultada): {
  estado: EstadoPago;
  devolucionParcial: boolean;
} {
  const detalle = o.status_detail ?? "";
  const conIntento = (o.transactions?.payments?.length ?? 0) > 0;
  switch (o.status ?? "") {
    case "processed":
      if (detalle === "refunded")
        return { estado: "devuelto", devolucionParcial: false };
      return {
        estado: "aprobado",
        devolucionParcial: detalle === "partially_refunded",
      };
    case "failed":
      return { estado: "rechazado", devolucionParcial: false };
    case "canceled":
    case "expired":
      return {
        estado: conIntento ? "rechazado" : "vencido",
        devolucionParcial: false,
      };
    case "refunded":
      return { estado: "devuelto", devolucionParcial: false };
    case "charged_back":
      return { estado: "contracargo", devolucionParcial: false };
    default:
      return { estado: "pendiente", devolucionParcial: false };
  }
}

export function resultadoDeOrder(
  o: OrderConsultada,
  idPedido: string,
): ResultadoDelMedio {
  const { estado, devolucionParcial } = estadoDeOrder(o);
  const pagos = o.transactions?.payments ?? [];
  const ultimo = pagos.length ? pagos[pagos.length - 1] : undefined;
  return {
    mpOrderId: o.id ?? idPedido,
    mpPagoId: typeof ultimo?.id === "string" ? ultimo.id.slice(0, 80) : null,
    referencia: o.external_reference ?? null,
    estadoMedio: (o.status ?? "desconocido").slice(0, 40),
    detalleMedio: o.status_detail ? o.status_detail.slice(0, 60) : null,
    estado,
    devolucionParcial,
    monto: numero(o.total_amount),
    moneda: o.currency ?? null,
    aprobadoEl: estado === "aprobado" ? fechaValida(o.last_updated_date) : null,
  };
}

export type DebitoConsultado = {
  id?: string;
  status?: string;
  external_reference?: string;
  init_point?: string;
  next_payment_date?: string;
  auto_recurring?: { transaction_amount?: number; currency_id?: string };
};

export function estadoDeDebito(
  status: string | undefined,
): EstadoDebito | null {
  if (status === "authorized") return "activo";
  if (status === "paused") return "pausado";
  if (status === "cancelled") return "cancelado";
  return null;
}

export function resultadoDeDebito(
  d: DebitoConsultado,
  idPedido: string,
): ResultadoDebito {
  const estado = estadoDeDebito(d.status);
  return {
    mpSuscripcionId: d.id ?? idPedido,
    referencia: d.external_reference ?? null,
    estadoMedio: (d.status ?? "desconocido").slice(0, 40),
    estado,
    monto: numero(d.auto_recurring?.transaction_amount),
    moneda: d.auto_recurring?.currency_id ?? null,
    paginaUrl:
      estado === null && esPaginaDeMercadoPago(d.init_point)
        ? (d.init_point ?? null)
        : null,
    proximoCobro: fechaValida(d.next_payment_date),
  };
}

export type CuotaConsultada = {
  id?: number | string;
  preapproval_id?: string;
  status?: string;
  transaction_amount?: number;
  currency_id?: string;
  last_modified?: string;
  payment?: { id?: number | string; status?: string; status_detail?: string };
};

export function estadoDeCuota(c: CuotaConsultada): EstadoPago | null {
  switch (c.payment?.status ?? "") {
    case "approved":
      return "aprobado";
    case "rejected":
    case "cancelled":
      return "rechazado";
    case "refunded":
      return "devuelto";
    case "charged_back":
      return "contracargo";
    default:
      return null;
  }
}

export function resultadoDeCuota(c: CuotaConsultada): ResultadoCuota {
  const estado = estadoDeCuota(c);
  const pago = c.payment?.id;
  return {
    mpSuscripcionId: String(c.preapproval_id ?? ""),
    mpCuotaId: String(c.id ?? ""),
    mpPagoId:
      pago === undefined || pago === null ? null : String(pago).slice(0, 80),
    estadoMedio:
      `${c.status ?? "desconocido"}/${c.payment?.status ?? "sin_pago"}`.slice(
        0,
        40,
      ),
    detalleMedio: c.payment?.status_detail
      ? c.payment.status_detail.slice(0, 60)
      : null,
    estado,
    monto: numero(c.transaction_amount),
    moneda: c.currency_id ?? null,
    aprobadoEl: estado === "aprobado" ? fechaValida(c.last_modified) : null,
  };
}

function numero(v: unknown): number | null {
  if (v === undefined || v === null || v === "") return null;
  const n = Number(v);
  return Number.isFinite(n) ? n : null;
}

/** Fecha ISO 8601 con hora, válida, o null. */
function fechaValida(f: string | undefined): string | null {
  if (typeof f !== "string" || f.length > 40 || !/^\d{4}-\d{2}-\d{2}T/.test(f))
    return null;
  return Number.isFinite(Date.parse(f)) ? f : null;
}

/** Solo https://www.mercadopago.com.ar (el dominio exacto de las páginas de pago y de débito). */
export function esPaginaDeMercadoPago(
  url: string | undefined | null,
): url is string {
  if (!url) return false;
  try {
    const u = new URL(url);
    return u.protocol === "https:" && u.hostname === "www.mercadopago.com.ar";
  } catch {
    return false;
  }
}
