import "server-only";
import { taparCredenciales } from "../motivo";
import type { Cuenta, ResultadoCuota, ResultadoDebito } from "../tipos";
import { pedirMp } from "./api";
import {
  resultadoDeCuota,
  resultadoDeDebito,
  type CuotaConsultada,
  type DebitoConsultado,
} from "./estados";

/**
 * Paquete de cobro · débito automático de Mercado Pago (suscripción sin plan asociado, `/preapproval`). Nuevo: el módulo de origen
 * no lo tenía (DISENO §7). Las dos formas (Blueprint §4.1):
 * - **con pago autorizado**: la app manda el token de la tarjeta (`card_token_id`) y la suscripción nace `authorized`;
 *   Mercado Pago cobra la primera cuota en el momento (comprobado el 21/11/2026 con la cuenta de prueba);
 * - **con pago pendiente**: sin tarjeta, nace `pending` y Mercado Pago devuelve la dirección (`init_point`) donde la
 *   persona la autoriza.
 * Pausar, reanudar, cambiar el monto y cancelar son un `PUT` sobre la misma suscripción.
 */

export const ID_DEBITO = /^[A-Za-z0-9]{1,64}$/;

export type AltaDeDebito = {
  /** Nuestra referencia (el objeto de la app). */
  referencia: string;
  concepto: string;
  monto: number;
  moneda?: string;
  /** Mail de quien paga en Mercado Pago (lo pide la API). */
  pagadorEmail: string;
  /** Adónde vuelve la persona después de autorizar (forma "con pago pendiente"). https. */
  volverA: string;
  /** Token de la tarjeta (forma "con pago autorizado"). Sin token: forma "con pago pendiente". */
  tokenTarjeta?: string;
  /** Clave para no duplicar el alta en Mercado Pago. Por defecto `debito-<referencia>`; conviene que cambie en cada alta nueva (por ejemplo, con un número de intento). */
  claveNoDuplicar?: string;
};

export type Debito = {
  cuenta: string;
  crear(a: AltaDeDebito): Promise<ResultadoDebito>;
  consultar(mpSuscripcionId: string): Promise<ResultadoDebito>;
  pausar(mpSuscripcionId: string): Promise<ResultadoDebito>;
  reanudar(mpSuscripcionId: string): Promise<ResultadoDebito>;
  cambiarMonto(
    mpSuscripcionId: string,
    monto: number,
    moneda?: string,
  ): Promise<ResultadoDebito>;
  cancelar(mpSuscripcionId: string): Promise<ResultadoDebito>;
  /** Una cuota (authorized payment) por su id: lo que llega en el aviso `subscription_authorized_payment`. */
  consultarCuota(mpCuotaId: string): Promise<ResultadoCuota>;
  /** Los débitos de Mercado Pago con esta referencia (también los que quedaron sueltos tras un alta con error). */
  buscarPorReferencia(referencia: string): Promise<ResultadoDebito[]>;
  /** Las cuotas de una suscripción (para "Revisar pago" y para reconciliar). Las que todavía no tienen id no vienen. */
  cuotas(mpSuscripcionId: string): Promise<ResultadoCuota[]>;
};

function validarId(id: string) {
  if (!ID_DEBITO.test(id)) throw new Error("Número de débito inválido.");
}

export function crearDebito(cuenta: Cuenta): Debito {
  const credencial = cuenta.credencial?.trim();
  if (!credencial)
    throw new Error(
      `Falta la credencial de Mercado Pago de la cuenta ${cuenta.codigo}.`,
    );
  taparCredenciales([credencial, cuenta.claveAvisos]);
  const cambiar = async (id: string, cuerpo: unknown) => {
    validarId(id);
    return resultadoDeDebito(
      await pedirMp<DebitoConsultado>(
        credencial,
        "PUT",
        `/preapproval/${id}`,
        cuerpo,
      ),
      id,
    );
  };

  async function buscarPorReferencia(
    referencia: string,
  ): Promise<ResultadoDebito[]> {
    const r = await pedirMp<{ results?: DebitoConsultado[] }>(
      credencial,
      "GET",
      `/preapproval/search?external_reference=${encodeURIComponent(referencia)}`,
    );
    return (r.results ?? [])
      .filter((d) => d.external_reference === referencia)
      .map((d) => resultadoDeDebito(d, d.id ?? ""));
  }

  return {
    cuenta: cuenta.codigo,

    async crear(a) {
      if (!a.volverA.startsWith("https://"))
        throw new Error(
          "La dirección de vuelta del débito tiene que ser https.",
        );
      const cuerpo: Record<string, unknown> = {
        reason: a.concepto.slice(0, 200),
        external_reference: a.referencia,
        payer_email: a.pagadorEmail,
        back_url: a.volverA,
        auto_recurring: {
          frequency: 1,
          frequency_type: "months",
          transaction_amount: Number(a.monto.toFixed(2)),
          currency_id: a.moneda ?? "ARS",
        },
        status: a.tokenTarjeta ? "authorized" : "pending",
      };
      if (a.tokenTarjeta) cuerpo.card_token_id = a.tokenTarjeta;
      try {
        const d = await pedirMp<DebitoConsultado>(
          credencial,
          "POST",
          "/preapproval",
          cuerpo,
          a.claveNoDuplicar ?? `debito-${a.referencia}`,
        );
        return resultadoDeDebito(d, d.id ?? "");
      } catch (e) {
        // Comprobado el 21/11/2026 con la cuenta de prueba: con una tarjeta que rechaza, Mercado Pago contesta 400
        // ("CC_VAL_433") pero IGUAL crea la suscripción e intenta cobrar la cuota. Para que no quede un débito suelto, se
        // buscan los de esta referencia y se cancelan los que no estén cancelados. Después se avisa el error de siempre.
        const sueltos = await buscarPorReferencia(a.referencia).catch(() => []);
        for (const s of sueltos)
          if (s.estado !== "cancelado")
            await cambiar(s.mpSuscripcionId, { status: "cancelled" }).catch(
              () => null,
            );
        throw e;
      }
    },

    buscarPorReferencia,

    async consultar(id) {
      validarId(id);
      return resultadoDeDebito(
        await pedirMp<DebitoConsultado>(
          credencial,
          "GET",
          `/preapproval/${id}`,
        ),
        id,
      );
    },
    pausar: (id) => cambiar(id, { status: "paused" }),
    reanudar: (id) => cambiar(id, { status: "authorized" }),
    cambiarMonto: (id, monto, moneda = "ARS") =>
      cambiar(id, {
        auto_recurring: {
          transaction_amount: Number(monto.toFixed(2)),
          currency_id: moneda,
        },
      }),
    cancelar: (id) => cambiar(id, { status: "cancelled" }),

    async consultarCuota(idCuota) {
      if (!/^\d{1,20}$/.test(idCuota))
        throw new Error("Número de cuota inválido.");
      return resultadoDeCuota(
        await pedirMp<CuotaConsultada>(
          credencial,
          "GET",
          `/authorized_payments/${idCuota}`,
        ),
      );
    },

    async cuotas(id) {
      validarId(id);
      // Revisión del 09/12/2026: si la respuesta dice que hay más cuotas (`paging.total`) que las que trajo, se piden
      // las páginas siguientes con `offset` (hasta 20). Si Mercado Pago repite una página (no toma el `offset`), corta.
      const todas: CuotaConsultada[] = [];
      const vistas = new Set<string>();
      for (let pagina = 0; pagina < 20; pagina++) {
        const desde = todas.length;
        const r = await pedirMp<{
          results?: CuotaConsultada[];
          paging?: { total?: number };
        }>(
          credencial,
          "GET",
          `/authorized_payments/search?preapproval_id=${id}${desde ? `&offset=${desde}` : ""}`,
        );
        const nuevas = (r.results ?? []).filter((c) => {
          const clave = JSON.stringify([c.id ?? null, c.payment?.id ?? null]);
          if (vistas.has(clave)) return false;
          vistas.add(clave);
          return true;
        });
        todas.push(...nuevas);
        const total = r.paging?.total;
        if (
          nuevas.length === 0 ||
          typeof total !== "number" ||
          todas.length >= total
        )
          break;
      }
      // Comprobado el 21/11/2026: apenas creada, la cuota puede venir en la búsqueda sin id todavía; esa se saltea.
      return todas
        .filter(
          (c) => c.id !== undefined && c.id !== null && String(c.id) !== "",
        )
        .map(resultadoDeCuota);
    },
  };
}
