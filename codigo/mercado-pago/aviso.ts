import "server-only";
import {
  aplicarCuota,
  aplicarCuotasDeDebito,
  aplicarResultado,
  anotarDebitoConsultado,
  registrarErrorDelMedio,
  type Origen,
} from "../servicio";
import { mensajeDeError } from "../motivo";
import type { BaseDeServidor, LimiteDeIntentos, MedioDePago } from "../tipos";
import type { Debito } from "./debito";
import { ID_DEBITO } from "./debito";
import { validarFirmaMercadoPago } from "./firma";
import { ID_ORDER } from "./medio";

/**
 * Paquete de cobro · avisos (webhooks) de Mercado Pago de UNA cuenta. Adaptado del módulo de origen (LEEME)
 * (`src/lib/cobros/mercado-pago/aviso.ts`):
 * - la clave de avisos es la de la cuenta (la pasa la app); sin clave, todo se rechaza. Sin firma válida o con `ts`
 *   fuera de la tolerancia: 401 y nada más (límite de intentos solo para estos, por IP);
 * - con firma válida se CONSULTA a Mercado Pago con la credencial de esa cuenta y se aplica lo consultado con esa
 *   cuenta, antes de contestar. De la dirección del aviso solo se usa el id. Si la consulta o la base fallan: 500, y
 *   Mercado Pago reintenta. Error permanente de la consulta (400/404): se registra una vez y se contesta 200;
 * - suma los avisos del débito automático: `subscription_preapproval` (alta y cambios) y
 *   `subscription_authorized_payment` (cada cuota).
 * Registros: solo tipo, id, resultado, el mensaje del error y tiempos. Nada de tarjeta ni del pagador.
 */

/** Tolerancia del `ts` de la firma: 30 minutos (en el módulo de origen los avisos reales llegaron con ~0 s). */
export const TOLERANCIA_TS_SEG = 30 * 60;

export type DependenciasAviso = {
  db: BaseDeServidor;
  medio: MedioDePago;
  debito: Debito;
  claveAvisos: string;
  limite: LimiteDeIntentos;
  ip: string;
  /** Lo que la app quiere hacer después de aplicar un aviso con éxito. No se espera ni puede romper la respuesta. */
  despuesDeAplicar?: () => void;
  ahoraMs?: number;
};

export function errorPermanente(e: unknown): 400 | 404 | null {
  const status =
    e && typeof e === "object" ? (e as { status?: unknown }).status : undefined;
  return status === 400 || status === 404 ? status : null;
}

function log(evento: string, datos: Record<string, unknown>) {
  console.info(`[cobros-mp] ${evento}`, JSON.stringify(datos));
}

type Tipo =
  "order" | "subscription_preapproval" | "subscription_authorized_payment";

function tipoConocido(tipo: string | null, id: string): Tipo | null {
  if (tipo === "order" && ID_ORDER.test(id)) return "order";
  if (tipo === "subscription_preapproval" && ID_DEBITO.test(id))
    return "subscription_preapproval";
  if (tipo === "subscription_authorized_payment" && /^\d{1,20}$/.test(id))
    return "subscription_authorized_payment";
  return null;
}

async function aplicarSegunTipo(
  tipo: Tipo,
  id: string,
  deps: DependenciasAviso,
  origen: Origen,
): Promise<string> {
  const cuenta = deps.medio.cuenta;
  if (tipo === "order") {
    const r = await deps.medio.consultar(id);
    return (await aplicarResultado(deps.db, cuenta, origen, r)).resultado;
  }
  if (tipo === "subscription_authorized_payment") {
    const c = await deps.debito.consultarCuota(id);
    return (
      (await aplicarCuota(deps.db, cuenta, origen, c))?.resultado ??
      "sin_resultado"
    );
  }
  const d = await deps.debito.consultar(id);
  const anotado = await anotarDebitoConsultado(deps.db, cuenta, d);
  // 007: una cuota que llegó antes que el débito quedó sin aplicar (la base contestó `debito_por_anotar`): al anotar el
  // débito se consultan y se aplican sus cuotas (lo ya aplicado vuelve como `repetido`).
  if (anotado === "debito_anotado")
    await aplicarCuotasDeDebito(
      { db: deps.db, debito: deps.debito },
      d.mpSuscripcionId,
      origen,
    );
  return anotado;
}

export async function recibirAvisoMercadoPago(
  request: Request,
  deps: DependenciasAviso,
): Promise<Response> {
  const t0 = performance.now();
  const q = new URL(request.url).searchParams;
  const dataId = q.get("data.id");
  const tipo = q.get("type") ?? q.get("topic");

  const firma = validarFirmaMercadoPago({
    xSignature: request.headers.get("x-signature"),
    xRequestId: request.headers.get("x-request-id"),
    dataId,
    secreto: deps.claveAvisos,
    toleranciaSeg: TOLERANCIA_TS_SEG,
    ahoraMs: deps.ahoraMs,
  });

  if (!firma.ok) {
    const limitado = await deps.limite(
      "aviso_mp_sin_firma",
      `ip:${deps.ip}`,
      30,
      600,
    );
    log("rechazado", {
      cuenta: deps.medio.cuenta,
      motivo: firma.motivo,
      limitado: limitado !== null,
      ms: Math.round(performance.now() - t0),
    });
    return new Response(null, { status: limitado ? 429 : 401 });
  }

  const id = dataId as string;
  const conocido = tipoConocido(tipo, id);
  if (!conocido) {
    log("ignorado", {
      cuenta: deps.medio.cuenta,
      tipo: tipo?.slice(0, 40) ?? null,
      ms: Math.round(performance.now() - t0),
    });
    return new Response(null, { status: 200 });
  }

  try {
    let resultado: string;
    try {
      resultado = await aplicarSegunTipo(conocido, id, deps, "aviso");
    } catch (e) {
      const status = errorPermanente(e);
      if (status === null) throw e;
      const r = await registrarErrorDelMedio(
        deps.db,
        deps.medio.cuenta,
        "aviso",
        id,
        `http_${status}`,
      );
      log("error_permanente", {
        cuenta: deps.medio.cuenta,
        tipo: conocido,
        id,
        status,
        resultado: r,
        ms: Math.round(performance.now() - t0),
      });
      return new Response(null, { status: 200 });
    }
    try {
      deps.despuesDeAplicar?.();
    } catch {
      // La pieza de la app no puede cambiar la respuesta a Mercado Pago.
    }
    log("aplicado", {
      cuenta: deps.medio.cuenta,
      tipo: conocido,
      id,
      resultado,
      ms: Math.round(performance.now() - t0),
    });
    return new Response(null, { status: 200 });
  } catch (e) {
    console.error(
      "[cobros-mp] error",
      JSON.stringify({
        cuenta: deps.medio.cuenta,
        id,
        error: mensajeDeError(e),
        ms: Math.round(performance.now() - t0),
      }),
    );
    return new Response(null, { status: 500 });
  }
}
