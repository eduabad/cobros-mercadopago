import type { Debito } from "./mercado-pago/debito";
import { mensajeDeError, registrarFallaDelMedio } from "./motivo";
import type { BaseDeServidor, ResultadoDebito } from "./tipos";

/**
 * Paquete de cobro · la cola de pedidos a Mercado Pago (pausar, reanudar, cambiar el monto y cancelar un débito). La base
 * los deja con `cobros_privado.pedir_mp` (desde las funciones de la app o del paquete) y el servidor los hace acá:
 * - **un solo proceso a la vez**: toma el candado `cola` (`cobros.tomar_candado`); si lo tiene otro, no hace nada;
 * - **de a uno y en orden**: lee `cobros.pedidos_pendientes` (de cada débito sale solo el pendiente más viejo) y los hace
 *   uno detrás del otro, con la credencial de la cuenta de cada pedido;
 * - confirma cada uno con `cobros.confirmar_pedido` (bien, o el error para reintentar en la próxima vuelta; a los 10
 *   intentos la base lo deja `fallido` y llama al gancho `pedido_fallido`). `pedido_inexistente` al confirmar no es un
 *   error: un pedido más nuevo del mismo débito reemplazó a este mientras se hacía, y sale en la vuelta siguiente;
 * - después de hacerlo, anota en `cobros.debitos` el estado y el monto que contestó Mercado Pago
 *   (`cobros.registrar_debito` o `cobros.registrar_debito_de_abono`).
 * Cada pedido se intenta una sola vez por vuelta. Nunca tira: devuelve el resumen.
 */

export type PedidoMp = {
  id: number;
  cuenta: string;
  tipo: "cambiar_monto" | "pausar" | "reanudar" | "cancelar";
  debito_id: string | null;
  mp_suscripcion_id: string;
  monto: number | string | null;
};

export type ResumenPedidos = {
  /** Otro proceso tenía el candado: no se hizo nada. */
  ocupado: boolean;
  hechos: number;
  /** Fallaron en esta vuelta (quedan para la próxima, o `fallido` si fue el intento 10). */
  conError: number;
  /** Reemplazados por uno más nuevo mientras se hacían. */
  reemplazados: number;
  /** La base falló: la vuelta se cortó (se reintenta en la próxima). */
  errorDeBase: string | null;
};

export type OpcionesPedidos = {
  /** Vida del candado, en segundos (1 a 3600). Por defecto 240: la tarea corre cada 5 minutos. */
  segundosCandado?: number;
  /** Pedidos por lectura (1 a 200). */
  limite?: number;
  /** Se deja de tomar pedidos nuevos pasado este tiempo, para soltar el candado antes de que venza. */
  tiempoMaximoMs?: number;
  ahora?: () => number;
};

const CANDADO = "cola";

async function rpc(
  db: BaseDeServidor,
  funcion: string,
  args: Record<string, unknown>,
): Promise<unknown> {
  const { data, error } = await db.rpc(funcion, args);
  if (error) throw new Error(error.message.slice(0, 200));
  return data;
}

/** El pedido en Mercado Pago. Si falla, se consulta: si el débito ya quedó como se pedía, cuenta como hecho. */
async function hacerEnMercadoPago(
  debito: Debito,
  p: PedidoMp,
): Promise<ResultadoDebito> {
  const id = p.mp_suscripcion_id;
  const monto = p.monto === null ? null : Number(p.monto);
  const pedir = () => {
    switch (p.tipo) {
      case "pausar":
        return debito.pausar(id);
      case "reanudar":
        return debito.reanudar(id);
      case "cancelar":
        return debito.cancelar(id);
      case "cambiar_monto":
        if (monto === null || !(monto > 0))
          throw new Error("Pedido de cambio de monto sin monto.");
        return debito.cambiarMonto(id, monto);
    }
  };
  try {
    return await pedir();
  } catch (e) {
    const ya = await debito.consultar(id).catch(() => null);
    if (ya && yaEsta(p, ya, monto)) return ya;
    throw e;
  }
}

function yaEsta(
  p: PedidoMp,
  d: ResultadoDebito,
  monto: number | null,
): boolean {
  if (p.tipo === "cancelar") return d.estado === "cancelado";
  if (p.tipo === "pausar") return d.estado === "pausado";
  if (p.tipo === "reanudar") return d.estado === "activo";
  return monto !== null && d.monto === monto;
}

/** Anota en la base el estado del débito que contestó Mercado Pago (si se sabe de qué débito es). */
async function anotarResultado(
  db: BaseDeServidor,
  p: PedidoMp,
  d: ResultadoDebito,
): Promise<void> {
  if (!p.debito_id || !d.estado || d.monto === null) return;
  const fila = await db
    .from("debitos")
    .select("id, objeto_id, abono_id")
    .eq("id", p.debito_id)
    .maybeSingle();
  if (fila.error || !fila.data) throw new Error("No se leyó el débito.");
  const f = fila.data as { objeto_id: string | null; abono_id: string | null };
  if (f.abono_id) {
    await rpc(db, "registrar_debito_de_abono", {
      p_cuenta: p.cuenta,
      p_abono: f.abono_id,
      p_mp_suscripcion_id: p.mp_suscripcion_id,
      p_monto: d.monto,
      p_estado: d.estado,
    });
  } else {
    await rpc(db, "registrar_debito", {
      p_cuenta: p.cuenta,
      p_objeto: f.objeto_id,
      p_mp_suscripcion_id: p.mp_suscripcion_id,
      p_monto: d.monto,
      p_estado: d.estado,
    });
  }
}

/**
 * Hace los pedidos pendientes. `debitoDe(cuenta)` devuelve el débito de Mercado Pago de esa cuenta (con su credencial):
 * por ejemplo, `(c) => cuentas(c).debito` con lo que arma `armarCuentas`.
 */
export async function procesarPedidos(
  deps: { db: BaseDeServidor; debitoDe: (cuenta: string) => Debito },
  opciones: OpcionesPedidos = {},
): Promise<ResumenPedidos> {
  const ahora = opciones.ahora ?? Date.now;
  const segundos = opciones.segundosCandado ?? 240;
  const tope = opciones.tiempoMaximoMs ?? (segundos * 1000) / 2;
  const res: ResumenPedidos = {
    ocupado: false,
    hechos: 0,
    conError: 0,
    reemplazados: 0,
    errorDeBase: null,
  };
  const inicio = ahora();
  let ficha: string | null;
  try {
    const f = await rpc(deps.db, "tomar_candado", {
      p_nombre: CANDADO,
      p_segundos: segundos,
    });
    ficha = typeof f === "string" && f ? f : null;
  } catch (e) {
    res.errorDeBase = mensajeDeError(e);
    return res;
  }
  if (!ficha) return { ...res, ocupado: true };

  const intentados = new Set<number>();
  try {
    for (;;) {
      const data = await rpc(deps.db, "pedidos_pendientes", {
        p_limite: opciones.limite ?? 50,
      });
      const nuevos = ((Array.isArray(data) ? data : []) as PedidoMp[]).filter(
        (p) => !intentados.has(Number(p.id)),
      );
      if (!nuevos.length) break;
      for (const p of nuevos) {
        if (ahora() - inicio > tope) return res;
        intentados.add(Number(p.id));
        await hacerUno(deps, p, res);
      }
    }
  } catch (e) {
    res.errorDeBase = mensajeDeError(e);
  } finally {
    await deps.db
      .rpc("soltar_candado", { p_nombre: CANDADO, p_ficha: ficha })
      .then(
        () => undefined,
        () => undefined,
      );
  }
  return res;
}

async function hacerUno(
  deps: { db: BaseDeServidor; debitoDe: (cuenta: string) => Debito },
  p: PedidoMp,
  res: ResumenPedidos,
): Promise<void> {
  let ok = true;
  let error: string | null = null;
  try {
    const d = await hacerEnMercadoPago(deps.debitoDe(p.cuenta), p);
    try {
      await anotarResultado(deps.db, p, d);
    } catch (e) {
      // Ya se hizo en Mercado Pago: se confirma igual. El aviso del débito vuelve a anotar el estado.
      console.error(
        "[cobros] pedido hecho sin anotar el débito",
        JSON.stringify({ pedido: p.id, error: mensajeDeError(e) }),
      );
    }
  } catch (e) {
    ok = false;
    error = mensajeDeError(e);
    registrarFallaDelMedio(`pedido_${p.tipo}`, p.cuenta, e, {
      pedido: String(p.id),
    });
  }
  const { error: errConfirmar } = await deps.db.rpc("confirmar_pedido", {
    p_pedido: p.id,
    p_ok: ok,
    p_error: error,
  });
  if (errConfirmar) {
    if (errConfirmar.message.includes("pedido_inexistente")) {
      res.reemplazados++;
      return;
    }
    throw new Error(errConfirmar.message.slice(0, 200));
  }
  if (ok) res.hechos++;
  else res.conError++;
}
