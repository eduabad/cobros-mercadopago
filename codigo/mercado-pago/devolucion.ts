import "server-only";
import { MercadoPagoConfig, Order } from "mercadopago";
import { taparCredenciales } from "../motivo";
import type { Cuenta } from "../tipos";
import { pedirMp } from "./api";
import { ID_ORDER } from "./medio";

/**
 * Paquete de cobro · devolución por la API de Mercado Pago, con clave para no duplicar (DISENO §7): la clave es el id
 * de la devolución de la base (`cobros.devoluciones.id`), así un segundo pedido de la misma devolución (reintento, doble
 * clic, dos procesos) no devuelve dos veces.
 * - Cobro puntual: `POST /v1/orders/{id}/refund` (total sin cuerpo; parcial con el pago de la order y el monto).
 * - Cuota de un débito: `POST /v1/payments/{id}/refunds` (la cuota es un pago, no una order).
 */

export type ResultadoDevolucion = {
  mpDevolucionId: string | null;
  estadoMedio: string;
};

export type Devolver = {
  cuenta: string;
  deOrder(p: {
    claveNoDuplicar: string;
    mpOrderId: string;
    mpPagoId?: string | null;
    monto?: number;
  }): Promise<ResultadoDevolucion>;
  deCuota(p: {
    claveNoDuplicar: string;
    mpPagoId: string;
    monto?: number;
  }): Promise<ResultadoDevolucion>;
};

/** Sin saldo en la cuenta que cobra: lo que Mercado Pago contesta cuando no alcanza para devolver (se anota `fallo_saldo`). */
export function esFaltaDeSaldo(e: unknown): boolean {
  if (!e || typeof e !== "object") return false;
  const o = e as {
    status?: unknown;
    message?: unknown;
    detalle?: { codigo?: unknown };
  };
  const texto = `${typeof o.message === "string" ? o.message : ""} ${typeof o.detalle?.codigo === "string" ? o.detalle.codigo : ""}`;
  return /insufficient|saldo|amount_not_available|balance/i.test(texto);
}

export function crearDevolucion(cuenta: Cuenta): Devolver {
  const credencial = cuenta.credencial?.trim();
  if (!credencial)
    throw new Error(
      `Falta la credencial de Mercado Pago de la cuenta ${cuenta.codigo}.`,
    );
  taparCredenciales([credencial, cuenta.claveAvisos]);
  const order = new Order(
    new MercadoPagoConfig({
      accessToken: credencial,
      options: { timeout: 10_000, maxRetries: 0 },
    }),
  );

  return {
    cuenta: cuenta.codigo,

    async deOrder({ claveNoDuplicar, mpOrderId, mpPagoId, monto }) {
      if (!ID_ORDER.test(mpOrderId))
        throw new Error("Número de operación inválido.");
      // 007: una devolución parcial necesita el pago de la order; sin él, Mercado Pago devolvería el total.
      if (monto !== undefined && !mpPagoId)
        throw new Error("Devolución parcial sin el pago de la operación.");
      const parcial = monto !== undefined && mpPagoId;
      const o = await order.refund({
        id: mpOrderId,
        body: parcial
          ? { transactions: [{ id: mpPagoId, amount: monto.toFixed(2) }] }
          : undefined,
        requestOptions: { idempotencyKey: `devolucion-${claveNoDuplicar}` },
      });
      const refunds =
        (o as { transactions?: { refunds?: { id?: string }[] } }).transactions
          ?.refunds ?? [];
      return {
        mpDevolucionId: refunds.length
          ? (refunds[refunds.length - 1].id ?? null)
          : null,
        estadoMedio: String(o.status ?? ""),
      };
    },

    async deCuota({ claveNoDuplicar, mpPagoId, monto }) {
      if (!/^\d{1,20}$/.test(mpPagoId))
        throw new Error("Número de pago inválido.");
      const r = await pedirMp<{ id?: number | string; status?: string }>(
        credencial,
        "POST",
        `/v1/payments/${mpPagoId}/refunds`,
        monto === undefined ? {} : { amount: Number(monto.toFixed(2)) },
        `devolucion-${claveNoDuplicar}`,
      );
      return {
        mpDevolucionId: r.id === undefined ? null : String(r.id),
        estadoMedio: String(r.status ?? ""),
      };
    },
  };
}
