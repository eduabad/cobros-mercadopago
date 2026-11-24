import "server-only";
import { MercadoPagoConfig, Order } from "mercadopago";
import { ErrorDelMedio, taparCredenciales } from "../motivo";
import type { Cuenta, MedioDePago } from "../tipos";
import { esPaginaDeMercadoPago, resultadoDeOrder } from "./estados";

/**
 * Paquete de cobro · Mercado Pago, Checkout Pro con la API de Orders. Adaptado del módulo de origen (LEEME)
 * (`src/lib/cobros/mercado-pago/medio.ts`):
 * - una conexión por cuenta con SU credencial (la pasa la app; el paquete no lee el entorno);
 * - la clave para no duplicar al crear la order es el id del pago (ficha §5.1): dos pedidos iguales no arman dos orders;
 * - la order: `type: online`, `processing_mode: manual`, monto total, nuestra referencia, sin efectivo
 *   (`not_allowed_types: ["ticket"]`), vencimiento en horas y las tres direcciones de vuelta. Cuotas permitidas: el
 *   control de monto es contra el total de la order, no contra lo pagado con interés.
 * Tope de 10 s por pedido y sin reintentos automáticos de la librería.
 */

/** Ids de order que se aceptan para consultar (ORD…, ORDTST…). */
export const ID_ORDER = /^[A-Za-z0-9_-]{1,64}$/;

function cliente(credencial: string): Order {
  return new Order(
    new MercadoPagoConfig({
      accessToken: credencial,
      options: { timeout: 10_000, maxRetries: 0 },
    }),
  );
}

export function crearMedio(cuenta: Cuenta): MedioDePago {
  const credencial = cuenta.credencial?.trim();
  if (!credencial)
    throw new Error(
      `Falta la credencial de Mercado Pago de la cuenta ${cuenta.codigo}.`,
    );
  taparCredenciales([credencial, cuenta.claveAvisos]);
  const order = cliente(credencial);

  return {
    cuenta: cuenta.codigo,

    async crearPagina({ referencia, monto, titulo, horas, vueltas }) {
      const total = monto.toFixed(2);
      const conHttps = vueltas.aprobado.startsWith("https://");
      const o = await order.create({
        body: {
          type: "online",
          processing_mode: "manual",
          total_amount: total,
          external_reference: referencia,
          description: titulo.slice(0, 150),
          items: [
            { title: titulo.slice(0, 150), unit_price: total, quantity: 1 },
          ],
          expiration_time: `PT${Math.max(1, Math.round(horas))}H`,
          config: {
            payment_method: { not_allowed_types: ["ticket"] },
            online: {
              success_url: vueltas.aprobado,
              failure_url: vueltas.rechazado,
              pending_url: vueltas.pendiente,
              ...(conHttps ? { auto_return: "all" as const } : {}),
            },
          },
        },
        requestOptions: { idempotencyKey: `pagina-${referencia}` },
      });
      if (!o.id || !esPaginaDeMercadoPago(o.checkout_url)) {
        throw new ErrorDelMedio("Respuesta inesperada de Mercado Pago.", {
          conId: Boolean(o.id),
        });
      }
      return {
        mpOrderId: o.id,
        paginaUrl: o.checkout_url,
        venceEl: new Date(Date.now() + horas * 3_600_000).toISOString(),
      };
    },

    async consultar(mpOrderId) {
      if (!ID_ORDER.test(mpOrderId))
        throw new Error("Número de operación inválido.");
      const o = await order.get({ id: mpOrderId });
      return resultadoDeOrder(o, mpOrderId);
    },

    async cancelar(mpOrderId) {
      if (!ID_ORDER.test(mpOrderId))
        throw new Error("Número de operación inválido.");
      await order.cancel({ id: mpOrderId });
    },
  };
}
