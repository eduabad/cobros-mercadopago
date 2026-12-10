import "server-only";
import type { Debito } from "./mercado-pago/debito";
import { errorPermanente } from "./mercado-pago/aviso";
import { mensajeDeError } from "./motivo";
import { aplicarCuota, registrarErrorDelMedio } from "./servicio";
import type { BaseDeServidor, ResultadoCuota } from "./tipos";

/**
 * Paquete de cobro · la revisión diaria de los débitos (base/008, 09/12/2026). Las cuotas de un débito y los cambios
 * que la persona hace desde Mercado Pago llegan por aviso; si un aviso se pierde, esta revisión le pregunta a Mercado
 * Pago por cada débito de la cuenta y anota lo que falte por el MISMO camino que el aviso (`aplicar_pago`, que no aplica
 * dos veces la misma cuota). Por cada débito, en este orden:
 * 1. las cuotas: solo las de ese débito, y no las que ya están en la base con el mismo estado (`cuotas_conocidas`). Un
 *    rechazo viejo, anterior a una cuota aprobada, no se anota (la persona está al día). Una cuota que falla no frena a
 *    las demás. Van antes que el estado: una cuota cobrada antes de una baja se acredita como con el aviso a tiempo;
 * 2. el estado y el monto: `registrar_debito_revisado` los copia con la fila bloqueada, salvo que el débito esté
 *    cancelado en la base o tenga un pedido esperando en la cola (el control y la escritura en el mismo momento);
 * 3. si todo salió bien, `debito_revisado` (va al final de la lista la próxima vez). Si algo falló, queda adelante.
 * La lista viene ordenada: primero los débitos en los días de su cobro mensual, después los revisados hace más tiempo.
 * Corta al llegar a `maxMs` (los que quedan, en `sinRevisar`). Solo con la credencial de la cuenta del débito.
 * Registros: solo el número del débito y el mensaje del error. Nada del pagador.
 */

export type FilaParaRevisar = {
  mp_suscripcion_id: string;
  estado: "activo" | "pausado" | "cancelado";
  monto: number;
  con_pedido: boolean;
  cuotas_conocidas: Record<string, string>;
};

export type ResultadoRevisionDeDebitos = {
  /** La base no devolvió la lista: no se revisó nada. */
  errorDeBase: boolean;
  revisados: number;
  /** Débitos a los que se les copió el estado o el monto de Mercado Pago. */
  estadosAnotados: number;
  /** Cuotas que se aplicaron ahora (las ya aplicadas por el aviso no cuentan). */
  cuotasAplicadas: number;
  /** Cuotas que la base dejó para revisar (por ejemplo, cobradas después de la baja). */
  cuotasParaRevisar: number;
  /** Débitos con algo que falló (se vuelven a mirar primero en la revisión siguiente). */
  fallas: number;
  sinRevisar: number;
};

export type OpcionesRevision = {
  /** Tiempo máximo para empezar a revisar un débito. Por defecto 35 s (deja margen en una función de 60 s). */
  maxMs?: number;
  /** Débitos consultados a la vez. Por defecto 6. */
  enParalelo?: number;
  /** Días que se sigue mirando un débito cancelado. Por defecto 40. */
  diasCancelado?: number;
  ahora?: () => number;
};

const ESTADOS = new Set(["activo", "pausado", "cancelado"]);

function filas(data: unknown): FilaParaRevisar[] | null {
  if (!Array.isArray(data)) return null;
  const salida: FilaParaRevisar[] = [];
  for (const x of data) {
    const f = x as Record<string, unknown>;
    if (
      typeof f.mp_suscripcion_id !== "string" ||
      !ESTADOS.has(String(f.estado))
    )
      return null;
    const conocidas =
      f.cuotas_conocidas && typeof f.cuotas_conocidas === "object"
        ? (f.cuotas_conocidas as Record<string, string>)
        : {};
    salida.push({
      mp_suscripcion_id: f.mp_suscripcion_id,
      estado: f.estado as FilaParaRevisar["estado"],
      monto: Number(f.monto),
      con_pedido: f.con_pedido === true,
      cuotas_conocidas: conocidas,
    });
  }
  return salida;
}

function idNumerico(c: ResultadoCuota): bigint | null {
  return /^\d{1,30}$/.test(c.mpCuotaId) ? BigInt(c.mpCuotaId) : null;
}

/** Las cuotas que hay que mandar a la base: de este débito, con resultado, nuevas o con otro estado. */
export function cuotasPorAplicar(
  f: FilaParaRevisar,
  cuotas: ResultadoCuota[],
): ResultadoCuota[] {
  const propias = cuotas
    .filter(
      (c) =>
        c.mpSuscripcionId === f.mp_suscripcion_id || c.mpSuscripcionId === "",
    )
    .map((c) => ({ ...c, mpSuscripcionId: f.mp_suscripcion_id }));
  const aprobadas = propias
    .filter((c) => c.estado === "aprobado")
    .map(idNumerico)
    .filter((x): x is bigint => x !== null);
  const ultimaAprobada = aprobadas.length
    ? aprobadas.reduce((a, b) => (a > b ? a : b))
    : null;
  return propias.filter((c) => {
    if (!c.estado || !c.mpPagoId) return false;
    if (f.cuotas_conocidas[c.mpPagoId] === c.estado) return false;
    const id = idNumerico(c);
    if (
      c.estado === "rechazado" &&
      ultimaAprobada !== null &&
      (id === null || id < ultimaAprobada)
    )
      return false;
    return true;
  });
}

type Parcial = {
  estado: boolean;
  aplicadas: number;
  paraRevisar: number;
  fallo: boolean;
};

function registrar(cuenta: string, id: string, e: unknown) {
  console.error(
    "[cobros] no se pudo revisar un débito",
    JSON.stringify({ cuenta, id, error: mensajeDeError(e) }),
  );
}

async function revisarUno(
  deps: { db: BaseDeServidor; debito: Debito },
  f: FilaParaRevisar,
): Promise<Parcial> {
  const cuenta = deps.debito.cuenta;
  const p: Parcial = {
    estado: false,
    aplicadas: 0,
    paraRevisar: 0,
    fallo: false,
  };
  const cuotas = await deps.debito.cuotas(f.mp_suscripcion_id);
  for (const c of cuotasPorAplicar(f, cuotas)) {
    try {
      const r = await aplicarCuota(deps.db, cuenta, "consulta", c);
      if (r?.resultado === "aplicado") p.aplicadas++;
      if (r?.resultado === "para_revisar") p.paraRevisar++;
    } catch (e) {
      p.fallo = true;
      registrar(cuenta, f.mp_suscripcion_id, e);
    }
  }
  if (f.estado !== "cancelado" && !f.con_pedido) {
    const d = await deps.debito.consultar(f.mp_suscripcion_id);
    if (
      d.mpSuscripcionId === f.mp_suscripcion_id &&
      d.estado !== null &&
      d.monto !== null &&
      (d.estado !== f.estado || d.monto !== f.monto)
    ) {
      const { data, error } = await deps.db.rpc("registrar_debito_revisado", {
        p_cuenta: cuenta,
        p_mp_suscripcion_id: f.mp_suscripcion_id,
        p_monto: d.monto,
        p_estado: d.estado,
      });
      if (error)
        throw new Error(`La base no aceptó el estado: ${error.message}`);
      p.estado = data === "anotado";
    }
  }
  if (!p.fallo) {
    const { error } = await deps.db.rpc("debito_revisado", {
      p_cuenta: cuenta,
      p_mp_suscripcion_id: f.mp_suscripcion_id,
    });
    if (error) throw new Error("La base no anotó la revisión.");
  }
  return p;
}

/** La revisión de los débitos de UNA cuenta (la del `debito` que se pasa). La llama la tarea diaria de la app. */
export async function revisarDebitos(
  deps: { db: BaseDeServidor; debito: Debito },
  opciones: OpcionesRevision = {},
): Promise<ResultadoRevisionDeDebitos> {
  const ahora = opciones.ahora ?? Date.now;
  const inicio = ahora();
  const maxMs = opciones.maxMs ?? 35_000;
  const enParalelo = Math.max(1, Math.min(opciones.enParalelo ?? 6, 10));
  const r: ResultadoRevisionDeDebitos = {
    errorDeBase: false,
    revisados: 0,
    estadosAnotados: 0,
    cuotasAplicadas: 0,
    cuotasParaRevisar: 0,
    fallas: 0,
    sinRevisar: 0,
  };
  const { data, error } = await deps.db.rpc("debitos_para_revisar", {
    p_cuenta: deps.debito.cuenta,
    p_dias_cancelado: opciones.diasCancelado ?? 40,
  });
  const cola = error ? null : filas(data);
  if (!cola) return { ...r, errorDeBase: true };
  const lista: FilaParaRevisar[] = cola;
  let siguiente = 0;

  async function trabajar() {
    while (siguiente < lista.length && ahora() - inicio < maxMs) {
      const f = lista[siguiente++];
      try {
        const p = await revisarUno(deps, f);
        r.revisados++;
        if (p.estado) r.estadosAnotados++;
        r.cuotasAplicadas += p.aplicadas;
        r.cuotasParaRevisar += p.paraRevisar;
        if (p.fallo) r.fallas++;
      } catch (e) {
        r.fallas++;
        const status = errorPermanente(e);
        if (status !== null)
          await registrarErrorDelMedio(
            deps.db,
            deps.debito.cuenta,
            "consulta",
            f.mp_suscripcion_id,
            `http_${status}`,
          ).catch(() => null);
        registrar(deps.debito.cuenta, f.mp_suscripcion_id, e);
      }
    }
  }

  await Promise.all(Array.from({ length: enParalelo }, trabajar));
  r.sinRevisar = lista.length - siguiente;
  return r;
}
