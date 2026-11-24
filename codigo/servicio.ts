import type { Debito } from "./mercado-pago/debito";
import { mensajeDeError, registrarFallaDelMedio } from "./motivo";
import type {
  BaseDeServidor,
  EstadoPago,
  MedioDePago,
  ResultadoAplicar,
  ResultadoCuota,
  ResultadoDebito,
  ResultadoDelMedio,
} from "./tipos";
import { estadoPago, resultadoAplicar } from "./tipos";

/**
 * Paquete de cobro · aplicar lo que dice Mercado Pago, crear la página de un pago y "Revisar pago". Adaptado del módulo de origen (LEEME) (`src/lib/cobros/servicio.ts`, DISENO §7): toda escritura pasa por las funciones del esquema `cobros`,
 * que solo ejecuta el servidor, siempre con la cuenta del medio que consultó. Nunca recibe lo que dice la dirección del
 * aviso: solo lo consultado con la credencial de esa cuenta.
 */

export type Origen = "aviso" | "consulta" | "interno";

async function rpc(
  db: BaseDeServidor,
  funcion: string,
  args: Record<string, unknown>,
): Promise<unknown> {
  const { data, error } = await db.rpc(funcion, args);
  if (error)
    throw new Error(
      `La base no aceptó ${funcion}: ${error.message}`.slice(0, 200),
    );
  return data;
}

/** Aplica un cobro puntual (order) consultado. Lo que no sea una order nuestra (sin referencia) deja el rastro. */
export async function aplicarResultado(
  db: BaseDeServidor,
  cuenta: string,
  origen: Origen,
  r: ResultadoDelMedio,
): Promise<ResultadoAplicar> {
  const data = await rpc(db, "aplicar_pago", {
    p_cuenta: cuenta,
    p_pago: esUuid(r.referencia) ? r.referencia : null,
    p_estado: r.estado,
    p_monto: r.monto,
    p_moneda: r.moneda,
    p_mp_order_id: r.mpOrderId,
    p_mp_pago_id: r.mpPagoId,
    p_aprobado_en: r.aprobadoEl,
    p_mp_suscripcion_id: null,
    p_origen: origen,
  });
  const res = resultadoAplicar(data);
  if (!res)
    throw new Error("Respuesta inesperada de la base al aplicar el pago.");
  return res;
}

/** Aplica una cuota de un débito automático consultada. Sin resultado todavía (programada): no hace nada. */
export async function aplicarCuota(
  db: BaseDeServidor,
  cuenta: string,
  origen: Origen,
  c: ResultadoCuota,
): Promise<ResultadoAplicar | null> {
  if (!c.estado || !c.mpPagoId) return null;
  const data = await rpc(db, "aplicar_pago", {
    p_cuenta: cuenta,
    p_pago: null,
    p_estado: c.estado,
    p_monto: c.monto,
    p_moneda: c.moneda,
    p_mp_order_id: null,
    p_mp_pago_id: c.mpPagoId,
    p_aprobado_en: c.aprobadoEl,
    p_mp_suscripcion_id: c.mpSuscripcionId,
    p_origen: origen,
  });
  const res = resultadoAplicar(data);
  if (!res)
    throw new Error("Respuesta inesperada de la base al aplicar la cuota.");
  return res;
}

/**
 * Anota en la base el alta o el cambio de estado de un débito consultado. Un débito todavía sin autorizar (forma "con
 * pago pendiente") no se anota: se anota cuando Mercado Pago lo da por autorizado.
 */
export async function anotarDebito(
  db: BaseDeServidor,
  cuenta: string,
  objeto: string,
  d: ResultadoDebito,
): Promise<string | null> {
  if (!d.estado || d.monto === null) return null;
  const data = await rpc(db, "registrar_debito", {
    p_cuenta: cuenta,
    p_objeto: objeto,
    p_mp_suscripcion_id: d.mpSuscripcionId,
    p_monto: d.monto,
    p_estado: d.estado,
  });
  return typeof data === "string" ? data : null;
}

/**
 * Anota un débito consultado (aviso `subscription_preapproval` o la cola de pedidos) por la forma que corresponda: si el
 * débito ya está en la base, por la suya; si no, la referencia es un abono de esa cuenta (`registrar_debito_de_abono`) o
 * un objeto de la app (`registrar_debito`). Sin autorizar todavía: no anota nada.
 */
export async function anotarDebitoConsultado(
  db: BaseDeServidor,
  cuenta: string,
  d: ResultadoDebito,
): Promise<"debito_anotado" | "debito_sin_autorizar" | "sin_referencia"> {
  if (!d.estado || d.monto === null) return "debito_sin_autorizar";
  const ya = await db
    .from("debitos")
    .select("id, objeto_id, abono_id")
    .eq("mp_suscripcion_id", d.mpSuscripcionId)
    .maybeSingle();
  if (ya.error) throw new Error("La base no devolvió el débito.");
  const fila = ya.data as {
    objeto_id: string | null;
    abono_id: string | null;
  } | null;
  let abono = fila?.abono_id ?? null;
  if (!fila && esUuid(d.referencia)) {
    const a = await db
      .from("abonos")
      .select("id")
      .eq("id", d.referencia)
      .eq("cuenta", cuenta)
      .maybeSingle();
    if (a.error) throw new Error("La base no devolvió el abono.");
    abono = a.data ? d.referencia : null;
  }
  if (abono) {
    await rpc(db, "registrar_debito_de_abono", {
      p_cuenta: cuenta,
      p_abono: abono,
      p_mp_suscripcion_id: d.mpSuscripcionId,
      p_monto: d.monto,
      p_estado: d.estado,
    });
    return "debito_anotado";
  }
  const objeto = fila ? fila.objeto_id : d.referencia;
  if (!fila && !esUuid(objeto)) return "sin_referencia";
  await rpc(db, "registrar_debito", {
    p_cuenta: cuenta,
    p_objeto: objeto,
    p_mp_suscripcion_id: d.mpSuscripcionId,
    p_monto: d.monto,
    p_estado: d.estado,
  });
  return "debito_anotado";
}

/** Consulta las cuotas de un débito y aplica las que tengan resultado (reconciliar o "Revisar pago"). */
export async function aplicarCuotasDeDebito(
  deps: { db: BaseDeServidor; debito: Debito },
  mpSuscripcionId: string,
  origen: Origen = "consulta",
): Promise<{ cuota: ResultadoCuota; resultado: ResultadoAplicar | null }[]> {
  const cuotas = await deps.debito.cuotas(mpSuscripcionId);
  const salida: {
    cuota: ResultadoCuota;
    resultado: ResultadoAplicar | null;
  }[] = [];
  for (const c of cuotas)
    salida.push({
      cuota: c,
      resultado: await aplicarCuota(deps.db, deps.debito.cuenta, origen, c),
    });
  return salida;
}

/** Error permanente de Mercado Pago al consultar una operación (400 o 404): el rastro, una vez por operación y código. */
export async function registrarErrorDelMedio(
  db: BaseDeServidor,
  cuenta: string,
  origen: Origen,
  mpRef: string,
  detalle: string,
): Promise<"anotado" | "repetido"> {
  const data = await rpc(db, "registrar_error", {
    p_cuenta: cuenta,
    p_origen: origen,
    p_mp_ref: mpRef,
    p_detalle: detalle,
  });
  if (data !== "anotado" && data !== "repetido")
    throw new Error("Respuesta inesperada de la base al registrar el error.");
  return data;
}

/**
 * Las direcciones de vuelta llevan el pago (`pago=<id>`), así la página de vuelta muestra el estado de ESE pago y no
 * solo el último (módulo de origen, A1 del barrido del 05/11).
 */
export function conPago<T extends Record<string, string>>(
  vueltas: T,
  pagoId: string,
): T {
  const agregar = (u: string) =>
    `${u}${u.includes("?") ? "&" : "?"}pago=${encodeURIComponent(pagoId)}`;
  return Object.fromEntries(
    Object.entries(vueltas).map(([k, v]) => [k, agregar(v)]),
  ) as T;
}

export type PagoAbierto = {
  /** Id del pago que abrió la app (`cobros_privado.abrir_pago`, a través de una función propia). */
  pago: string;
  monto: number;
  concepto: string;
  /** Si el pago ya tenía página (se reusa), su dirección. */
  paginaUrl?: string | null;
  /** Order del pago que se reemplazó: se cancela en Mercado Pago para que no se pueda pagar más. */
  reemplazadoMpOrderId?: string | null;
};

export type ResultadoPagina =
  | { ok: true; paginaUrl: string; reusada: boolean }
  | { ok: false; error: "medio" | "base" };

/**
 * Crea la página de Mercado Pago de un pago que ya abrió la app y la guarda (`cobros.registrar_order`). Cancela la
 * order reemplazada; si la cancelación falla se registra y se sigue (si igual se pagara, queda para revisar).
 */
export async function crearPaginaDePago(
  deps: { db: BaseDeServidor; medio: MedioDePago },
  p: PagoAbierto & {
    titulo: string;
    vueltas: { aprobado: string; rechazado: string; pendiente: string };
    horas?: number;
  },
): Promise<ResultadoPagina> {
  if (p.reemplazadoMpOrderId) {
    try {
      await deps.medio.cancelar(p.reemplazadoMpOrderId);
    } catch (e) {
      console.error(
        "[cobros] no se pudo cancelar la página reemplazada",
        JSON.stringify({
          id: p.reemplazadoMpOrderId,
          error: mensajeDeError(e),
        }),
      );
    }
  }
  if (p.paginaUrl) return { ok: true, paginaUrl: p.paginaUrl, reusada: true };
  const horas = p.horas ?? 2;
  let pagina;
  try {
    pagina = await deps.medio.crearPagina({
      referencia: p.pago,
      monto: p.monto,
      titulo: p.titulo,
      horas,
      vueltas: conPago(p.vueltas, p.pago),
    });
  } catch (e) {
    registrarFallaDelMedio("crear_pagina", deps.medio.cuenta, e, {
      pagoId: p.pago,
    });
    return { ok: false, error: "medio" };
  }
  try {
    await rpc(deps.db, "registrar_order", {
      p_pago: p.pago,
      p_mp_order_id: pagina.mpOrderId,
      p_pagina_url: pagina.paginaUrl,
      p_vence_en: pagina.venceEl,
    });
  } catch {
    // No quedó guardada (por ejemplo, otro pedido guardó otra order antes): esta sobra y se cancela.
    try {
      await deps.medio.cancelar(pagina.mpOrderId);
    } catch (e) {
      console.error(
        "[cobros] no se pudo cancelar la página que sobró",
        JSON.stringify({ id: pagina.mpOrderId, error: mensajeDeError(e) }),
      );
    }
    return { ok: false, error: "base" };
  }
  return { ok: true, paginaUrl: pagina.paginaUrl, reusada: false };
}

export type ResultadoRevisar =
  | { ok: true; estado: EstadoPago; paraRevisar: boolean }
  | { ok: false; error: "no_encontrado" | "medio" | "base" };

/**
 * "Revisar pago": consulta a Mercado Pago un pago pendiente de `pagadorId` y aplica la misma regla que el aviso. Un pago
 * que no es de esa persona no se consulta (mismo error que uno que no existe). `pagadorId` lo pone la app desde la sesión.
 */
export async function revisarPago(
  deps: { db: BaseDeServidor; medio: MedioDePago },
  p: { pagadorId: string; pagoId: string },
): Promise<ResultadoRevisar> {
  const leer = () =>
    deps.db
      .from("pagos")
      .select("id, cuenta, estado, mp_order_id, para_revisar")
      .eq("id", p.pagoId)
      .eq("pagador_id", p.pagadorId)
      .maybeSingle();
  const antes = await leer();
  if (antes.error) return { ok: false, error: "base" };
  if (!antes.data) return { ok: false, error: "no_encontrado" };
  const fila = antes.data as {
    cuenta: unknown;
    estado: unknown;
    mp_order_id: unknown;
    para_revisar: unknown;
  };
  const estado = estadoPago(fila.estado);
  if (!estado || fila.cuenta !== deps.medio.cuenta)
    return { ok: false, error: estado ? "no_encontrado" : "base" };
  if (
    estado !== "pendiente" ||
    typeof fila.mp_order_id !== "string" ||
    !fila.mp_order_id
  ) {
    return { ok: true, estado, paraRevisar: fila.para_revisar === true };
  }
  let r: ResultadoDelMedio;
  try {
    r = await deps.medio.consultar(fila.mp_order_id);
  } catch (e) {
    registrarFallaDelMedio("revisar_pago", deps.medio.cuenta, e, {
      pagoId: p.pagoId,
    });
    return { ok: false, error: "medio" };
  }
  try {
    await aplicarResultado(deps.db, deps.medio.cuenta, "consulta", r);
  } catch {
    return { ok: false, error: "base" };
  }
  const despues = await leer();
  const nueva =
    despues.error || !despues.data
      ? null
      : (despues.data as { estado: unknown; para_revisar: unknown });
  const final = nueva ? estadoPago(nueva.estado) : null;
  if (!nueva || !final) return { ok: false, error: "base" };
  return { ok: true, estado: final, paraRevisar: nueva.para_revisar === true };
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export function esUuid(v: unknown): v is string {
  return typeof v === "string" && UUID.test(v);
}
