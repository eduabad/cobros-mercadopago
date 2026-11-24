import type { Debito } from "../mercado-pago/debito";
import { mensajeDeError, registrarFallaDelMedio } from "../motivo";
import {
  aplicarCuotasDeDebito,
  aplicarResultado,
  crearPaginaDePago,
} from "../servicio";
import type {
  BaseDeServidor,
  EstadoDebito,
  EstadoPago,
  MedioDePago,
  ResultadoDelMedio,
} from "../tipos";

/**
 * Paquete de cobro · el programa de la cuota por período ("abonos", base/004-abonos.sql). Adaptado de `crearCobro` y
 * `anularPendientesConOtroPrecio` del módulo de origen (LEEME, "De dónde sale"). Las reglas (vencimiento, gracia,
 * prueba, cortesía, baja, período al acreditar) viven en la base; acá solo se habla con Mercado Pago y se llama a las
 * funciones del servidor. `pagadorId` lo pone la app desde la sesión, nunca del pedido del navegador: un abono de otra
 * persona da el mismo error que uno que no existe.
 * La cuota se aplica como cualquier pago: el aviso de Mercado Pago (`recibirAvisoMercadoPago`) o "Revisar pago".
 */

type Fallo<E extends string> = { ok: false; error: E };

async function llamar(
  db: BaseDeServidor,
  funcion: string,
  args: Record<string, unknown>,
): Promise<{ data: unknown; error: string | null }> {
  const { data, error } = await db.rpc(funcion, args);
  return { data, error: error ? error.message : null };
}

const primera = (data: unknown): Record<string, unknown> | null => {
  const f = Array.isArray(data) ? data[0] : data;
  return f && typeof f === "object" ? (f as Record<string, unknown>) : null;
};

/** El error de la base si es uno de los conocidos; si no, `base`. */
function conocido<E extends string>(
  mensaje: string,
  lista: readonly E[],
): E | "base" {
  return lista.find((e) => mensaje.includes(e)) ?? "base";
}

type DatosDeAbono = {
  abono_id: string;
  cuenta: string;
  pagador_id: string | null;
  plan_codigo: string;
  plan_nombre: string;
  precio: number | string;
  moneda: string;
};

/** El abono con su plan vigente, solo si es de `pagadorId`. */
async function abonoDe(
  db: BaseDeServidor,
  abonoId: string,
  pagadorId: string,
): Promise<DatosDeAbono | "abono_inexistente" | "base"> {
  const r = await llamar(db, "datos_de_abono", { p_abono: abonoId });
  if (r.error) return "base";
  const f = primera(r.data) as DatosDeAbono | null;
  if (!f || f.pagador_id !== pagadorId) return "abono_inexistente";
  return f;
}

// ---------------------------------------------------------------- alta

export type ResultadoAlta =
  | { ok: true; abonoId: string }
  | Fallo<"sin_plan" | "ya_tiene_abono" | "pagador_invalido" | "base">;

/** Alta del abono de una persona con el plan vigente (con sus días de prueba). Uno por persona y cuenta. */
export async function darDeAltaAbono(
  db: BaseDeServidor,
  p: {
    cuenta: string;
    plan: string;
    pagadorId: string;
    objetoId?: string | null;
  },
): Promise<ResultadoAlta> {
  const r = await llamar(db, "alta_de_abono", {
    p_cuenta: p.cuenta,
    p_plan_codigo: p.plan,
    p_pagador: p.pagadorId,
    p_objeto: p.objetoId ?? null,
  });
  if (r.error)
    return {
      ok: false,
      error: conocido(r.error, [
        "sin_plan",
        "ya_tiene_abono",
        "pagador_invalido",
      ] as const),
    };
  if (typeof r.data !== "string") return { ok: false, error: "base" };
  return { ok: true, abonoId: r.data };
}

// ---------------------------------------------------------------- pagar una cuota con la página de Mercado Pago

const ERRORES_COBRO = [
  "abono_inexistente",
  "cortesia",
  "todavia_no",
  "sin_precio",
] as const;
export type ErrorCobro =
  (typeof ERRORES_COBRO)[number] | "sin_reemplazo" | "medio" | "base";

export type ResultadoCobro =
  | { ok: true; paginaUrl: string; pagoId: string; reusado: boolean }
  | { ok: false; error: ErrorCobro; estado?: EstadoPago };

/**
 * ¿Se puede reemplazar el cobro pendiente después de consultar su order? Sí si Mercado Pago lo da por terminado sin
 * cobrar (vencido, rechazado, devuelto, contracargo) o pendiente sin intento en curso (`created`, o `action_required`
 * con `waiting_retry`: el intento se rechazó y la order sigue abierta). No si salió aprobado, si se está procesando o
 * si es un estado que no se conoce: crear otro podría cobrar dos veces.
 */
export function sePuedeReemplazar(r: ResultadoDelMedio): boolean {
  if (["vencido", "rechazado", "devuelto", "contracargo"].includes(r.estado))
    return true;
  if (r.estado !== "pendiente") return false;
  return (
    r.estadoMedio === "created" ||
    (r.estadoMedio === "action_required" && r.detalleMedio === "waiting_retry")
  );
}

/**
 * Abre (o reusa) el cobro de la cuota del abono con el precio vigente y su página de pago. Antes de reemplazar un
 * pendiente que ya tiene order se le pregunta a Mercado Pago y se aplica lo que diga: si está pagado o en curso, no se
 * crea otro (`sin_reemplazo`). La página dura lo que diga el plan (`horas_pagina`).
 */
export async function pagarCuota(
  deps: { db: BaseDeServidor; medio: MedioDePago },
  p: {
    abonoId: string;
    pagadorId: string;
    titulo: (nombreDelPlan: string) => string;
    vueltas: { aprobado: string; rechazado: string; pendiente: string };
  },
): Promise<ResultadoCobro> {
  const a = await abonoDe(deps.db, p.abonoId, p.pagadorId);
  if (typeof a === "string") return { ok: false, error: a };
  if (a.cuenta !== deps.medio.cuenta)
    return { ok: false, error: "abono_inexistente" };

  const previo = await llamar(deps.db, "pendiente_a_reemplazar", {
    p_abono: p.abonoId,
  });
  if (previo.error) return { ok: false, error: "base" };
  const viejo = primera(previo.data) as {
    pago_id: string;
    mp_order_id: string;
  } | null;
  if (viejo?.mp_order_id) {
    let r: ResultadoDelMedio;
    try {
      r = await deps.medio.consultar(viejo.mp_order_id);
    } catch (e) {
      registrarFallaDelMedio(
        "consultar_antes_de_reemplazar",
        deps.medio.cuenta,
        e,
        {
          pagoId: viejo.pago_id,
        },
      );
      return { ok: false, error: "medio" };
    }
    try {
      await aplicarResultado(deps.db, deps.medio.cuenta, "consulta", r);
    } catch {
      return { ok: false, error: "base" };
    }
    if (!sePuedeReemplazar(r))
      return { ok: false, error: "sin_reemplazo", estado: r.estado };
  }

  const ab = await llamar(deps.db, "abrir_pago_de_abono", {
    p_abono: p.abonoId,
  });
  if (ab.error) return { ok: false, error: conocido(ab.error, ERRORES_COBRO) };
  const f = primera(ab.data) as {
    pago_id: string;
    monto: number | string;
    plan_nombre: string;
    pagina_url: string | null;
    reusado: boolean;
    reemplazado_mp_order_id: string | null;
    horas_pagina: number;
  } | null;
  if (!f) return { ok: false, error: "base" };
  const titulo = p.titulo(f.plan_nombre);
  const r = await crearPaginaDePago(deps, {
    pago: f.pago_id,
    monto: Number(f.monto),
    concepto: titulo,
    titulo,
    paginaUrl: f.pagina_url,
    reemplazadoMpOrderId: f.reemplazado_mp_order_id,
    vueltas: p.vueltas,
    horas: f.horas_pagina,
  });
  if (!r.ok) return { ok: false, error: r.error };
  return {
    ok: true,
    paginaUrl: r.paginaUrl,
    pagoId: f.pago_id,
    reusado: r.reusada,
  };
}

// ---------------------------------------------------------------- débito automático del abono

export type ResultadoDebitoDeAbono =
  | {
      ok: true;
      mpSuscripcionId: string;
      /** null: espera que la persona lo autorice en Mercado Pago (`paginaUrl`). */
      estado: EstadoDebito | null;
      paginaUrl: string | null;
      cuotasAplicadas: number;
    }
  | Fallo<
      | "abono_inexistente"
      | "ya_tiene_debito"
      /** Otra alta del mismo abono está en curso (candado del abono). */
      | "ocupado"
      /** Mercado Pago devolvió un débito ya cancelado: no se anota. */
      | "debito_cancelado"
      | "medio"
      | "base"
    >;

type AltaDeDebitoDeAbono = {
  abonoId: string;
  pagadorId: string;
  /** Mail de quien paga: el de la sesión (nunca el que manda el navegador). */
  pagadorEmail: string;
  volverA: string;
  tokenTarjeta?: string;
  concepto?: (nombreDelPlan: string) => string;
};

/**
 * Alta del débito automático del abono, por el precio vigente del plan. Con `tokenTarjeta` (forma "con pago
 * autorizado") nace activo y Mercado Pago cobra la primera cuota en el momento: se anota el débito y se aplican las
 * cuotas que ya tengan resultado (las que todavía no aparecen llegan por el aviso). Sin token, devuelve la dirección
 * donde la persona lo autoriza; se anota cuando llega el aviso del débito. Un solo débito activo o pausado por abono:
 * dos altas a la vez del mismo abono se ordenan con un candado por abono (la segunda da `ocupado`), y si igual quedaran
 * dos, la base pide cancelar el nuevo (`debito_repetido`). La clave para no duplicar en Mercado Pago lleva un número de
 * intento guardado en la base (`cobros.nuevo_intento_de_debito`): una nueva alta después de una baja crea otro débito.
 * Antes de crearlo saca la baja pedida del abono (`cobros.retomar_abono`): la persona vuelve a pagar. Si después
 * Mercado Pago falla, la baja queda sacada y el abono sigue con su vencimiento de siempre.
 */
export async function altaDeDebito(
  deps: { db: BaseDeServidor; debito: Debito },
  p: AltaDeDebitoDeAbono,
): Promise<ResultadoDebitoDeAbono> {
  const nombre = `alta_debito:${p.abonoId.toLowerCase()}`;
  const c = await llamar(deps.db, "tomar_candado", { p_nombre: nombre, p_segundos: 120 });
  if (c.error) return { ok: false, error: "base" };
  if (typeof c.data !== "string" || !c.data) return { ok: false, error: "ocupado" };
  try {
    return await altaBajoCandado(deps, p);
  } finally {
    await llamar(deps.db, "soltar_candado", { p_nombre: nombre, p_ficha: c.data });
  }
}

async function altaBajoCandado(
  deps: { db: BaseDeServidor; debito: Debito },
  p: AltaDeDebitoDeAbono,
): Promise<ResultadoDebitoDeAbono> {
  const a = await abonoDe(deps.db, p.abonoId, p.pagadorId);
  if (typeof a === "string") return { ok: false, error: a };
  if (a.cuenta !== deps.debito.cuenta)
    return { ok: false, error: "abono_inexistente" };
  for (const estado of ["activo", "pausado"]) {
    const ya = await deps.db
      .from("debitos")
      .select("id")
      .eq("abono_id", p.abonoId)
      .eq("estado", estado)
      .maybeSingle();
    if (ya.error) return { ok: false, error: "base" };
    if (ya.data) return { ok: false, error: "ya_tiene_debito" };
  }
  // Volver a pagar con débito saca la baja pedida: si no, sus cuotas quedarían para revisar (cobro_tras_baja).
  const retomado = await llamar(deps.db, "retomar_abono", { p_abono: p.abonoId, p_pagador: p.pagadorId });
  if (retomado.error) return { ok: false, error: conocido(retomado.error, ["abono_inexistente"] as const) };
  const intento = await llamar(deps.db, "nuevo_intento_de_debito", { p_abono: p.abonoId });
  if (intento.error || typeof intento.data !== "number") return { ok: false, error: "base" };
  let d;
  try {
    d = await deps.debito.crear({
      claveNoDuplicar: `debito-${p.abonoId}-${intento.data}`,
      referencia: p.abonoId,
      concepto: p.concepto ? p.concepto(a.plan_nombre) : a.plan_nombre,
      monto: Number(a.precio),
      moneda: a.moneda,
      pagadorEmail: p.pagadorEmail,
      volverA: p.volverA,
      tokenTarjeta: p.tokenTarjeta,
    });
  } catch (e) {
    registrarFallaDelMedio("alta_debito", deps.debito.cuenta, e, {
      abonoId: p.abonoId,
    });
    return { ok: false, error: "medio" };
  }
  if (d.estado === "cancelado") return { ok: false, error: "debito_cancelado" };
  let cuotas = 0;
  if (d.estado && d.monto !== null) {
    const r = await llamar(deps.db, "registrar_debito_de_abono", {
      p_cuenta: a.cuenta,
      p_abono: p.abonoId,
      p_mp_suscripcion_id: d.mpSuscripcionId,
      p_monto: d.monto,
      p_estado: d.estado,
    });
    if (r.error) {
      // El débito ya existe en Mercado Pago: el aviso del débito lo vuelve a anotar.
      console.error(
        "[cobros] débito creado sin anotar",
        JSON.stringify({
          abono: p.abonoId,
          id: d.mpSuscripcionId,
          error: r.error.slice(0, 200),
        }),
      );
      return { ok: false, error: "base" };
    }
    try {
      const aplicadas = await aplicarCuotasDeDebito(deps, d.mpSuscripcionId);
      cuotas = aplicadas.filter(
        (x) => x.resultado?.resultado === "aplicado",
      ).length;
    } catch (e) {
      // La primera cuota llega igual por el aviso.
      console.error(
        "[cobros] no se aplicaron las cuotas del débito nuevo",
        JSON.stringify({ id: d.mpSuscripcionId, error: mensajeDeError(e) }),
      );
    }
  }
  return {
    ok: true,
    mpSuscripcionId: d.mpSuscripcionId,
    estado: d.estado,
    paginaUrl: d.paginaUrl,
    cuotasAplicadas: cuotas,
  };
}

// ---------------------------------------------------------------- baja

export type ResultadoBaja =
  | {
      ok: true;
      /** false si no quedó la baja sin renovación (no está al día o está en cortesía); los débitos se piden cancelar igual. */
      baja: boolean;
      motivo: "no_al_dia" | "cortesia" | null;
      pagadoHasta: string;
      /** Ya estaba pedida. */
      ya: boolean;
      /** Débitos que se pidieron cancelar en Mercado Pago (los hace `procesarPedidos`). */
      debitos: number;
    }
  | Fallo<"abono_inexistente" | "base">;

/** La persona da de baja su abono: corte el día del vencimiento y cancelar sus débitos (por la cola de pedidos). */
export async function pedirBaja(
  db: BaseDeServidor,
  p: { abonoId: string; pagadorId: string; motivo?: string },
): Promise<ResultadoBaja> {
  const r = await llamar(db, "baja_de_abono", {
    p_abono: p.abonoId,
    p_pagador: p.pagadorId,
    p_motivo: p.motivo ?? "baja",
  });
  if (r.error)
    return {
      ok: false,
      error: conocido(r.error, ["abono_inexistente"] as const),
    };
  const j = primera(r.data);
  if (!j) return { ok: false, error: "base" };
  const motivo =
    j.motivo === "no_al_dia" || j.motivo === "cortesia" ? j.motivo : null;
  return {
    ok: true,
    baja: j.baja === true,
    motivo,
    pagadoHasta: String(j.pagado_hasta),
    ya: j.ya === true,
    debitos: Number(j.debitos ?? 0),
  };
}

// ---------------------------------------------------------------- cambio de precio

export type ResultadoCambioDePrecio = {
  revisados: number;
  anulados: number;
  fallas: number;
  /** Débitos a los que se pidió cambiar el monto (los hace `procesarPedidos`). */
  debitos: number;
};

/**
 * Después de cargar un precio nuevo (cuando ya rige; por ejemplo, la tarea diaria): los cobros pendientes con order y el
 * precio viejo se consultan a Mercado Pago (y se aplica lo que diga); si nadie los pagó ni los está pagando, se cancela
 * la order y el cobro pasa a vencido. Si la consulta falla, ese cobro queda como estaba (se reemplaza en el próximo
 * "Pagar"). Además pide cambiar el monto de los débitos del plan. Nunca tira.
 */
export async function aplicarCambioDePrecio(
  deps: { db: BaseDeServidor; medio: MedioDePago },
  p: { plan: string },
): Promise<ResultadoCambioDePrecio> {
  const cuenta = deps.medio.cuenta;
  const res: ResultadoCambioDePrecio = {
    revisados: 0,
    anulados: 0,
    fallas: 0,
    debitos: 0,
  };
  const lista = await llamar(deps.db, "pendientes_con_otro_precio", {
    p_cuenta: cuenta,
    p_plan_codigo: p.plan,
  });
  if (lista.error) {
    res.fallas++;
  } else {
    for (const f of (Array.isArray(lista.data) ? lista.data : []) as {
      pago_id: string;
      mp_order_id: string;
    }[]) {
      res.revisados++;
      try {
        const r = await deps.medio.consultar(f.mp_order_id);
        await aplicarResultado(deps.db, cuenta, "consulta", r);
        if (!sePuedeReemplazar(r)) continue;
        try {
          await deps.medio.cancelar(f.mp_order_id);
        } catch (e) {
          // Si igual se pagara, el aprobado queda para revisar (cobro vencido).
          console.error(
            "[cobros] no se pudo cancelar la página con el precio viejo",
            JSON.stringify({ id: f.mp_order_id, error: mensajeDeError(e) }),
          );
        }
        const v = await llamar(deps.db, "vencer_pendiente_otro_precio", {
          p_pago: f.pago_id,
        });
        if (v.error) throw new Error(v.error);
        if (v.data === true) res.anulados++;
      } catch (e) {
        registrarFallaDelMedio("anular_precio_viejo", cuenta, e, {
          pagoId: f.pago_id,
        });
        res.fallas++;
      }
    }
  }
  const aj = await llamar(deps.db, "ajustar_debitos_al_precio", {
    p_cuenta: cuenta,
    p_plan_codigo: p.plan,
  });
  if (aj.error) res.fallas++;
  else res.debitos = Number(aj.data ?? 0);
  return res;
}
