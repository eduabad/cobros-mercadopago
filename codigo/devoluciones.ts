import type { Devolver } from "./mercado-pago/devolucion";
import { esFaltaDeSaldo } from "./mercado-pago/devolucion";
import { registrarFallaDelMedio } from "./motivo";
import type { BaseDeServidor } from "./tipos";

/**
 * Paquete de cobro · hacer en Mercado Pago una devolución que la app ya pidió (`cobros_privado.pedir_devolucion`, a
 * través de una función propia) y anotar el resultado (`cobros.registrar_devolucion`). La clave para no duplicar es el
 * id de la devolución: si el mismo pedido se repite, Mercado Pago contesta lo mismo sin devolver otra vez.
 */

export type ResultadoHacerDevolucion =
  | { ok: true; estado: "hecha" | "fallo_saldo"; mpDevolucionId: string | null }
  | { ok: false; error: "no_encontrada" | "ya_resuelta" | "medio" | "base" };

type FilaDevolucion = {
  id: string;
  cuenta: string;
  pago_id: string;
  monto: number | string;
  estado: string;
};
type FilaPago = {
  forma: string;
  monto: number | string;
  mp_order_id: string | null;
  mp_pago_id: string | null;
};

export async function hacerDevolucion(
  deps: { db: BaseDeServidor; devolver: Devolver },
  devolucionId: string,
): Promise<ResultadoHacerDevolucion> {
  const dv = await deps.db
    .from("devoluciones")
    .select("id, cuenta, pago_id, monto, estado")
    .eq("id", devolucionId)
    .maybeSingle();
  if (dv.error) return { ok: false, error: "base" };
  const d = dv.data as FilaDevolucion | null;
  if (!d || d.cuenta !== deps.devolver.cuenta)
    return { ok: false, error: "no_encontrada" };
  if (d.estado === "hecha" || d.estado === "manual")
    return { ok: false, error: "ya_resuelta" };
  const pg = await deps.db
    .from("pagos")
    .select("forma, monto, mp_order_id, mp_pago_id")
    .eq("id", d.pago_id)
    .maybeSingle();
  if (pg.error || !pg.data) return { ok: false, error: "base" };
  const p = pg.data as FilaPago;
  const monto = Number(d.monto);
  const total = monto >= Number(p.monto);

  let r;
  try {
    if (p.forma === "debito") {
      if (!p.mp_pago_id) return { ok: false, error: "base" };
      r = await deps.devolver.deCuota({
        claveNoDuplicar: d.id,
        mpPagoId: p.mp_pago_id,
        monto: total ? undefined : monto,
      });
    } else {
      if (!p.mp_order_id) return { ok: false, error: "base" };
      r = await deps.devolver.deOrder({
        claveNoDuplicar: d.id,
        mpOrderId: p.mp_order_id,
        mpPagoId: p.mp_pago_id,
        monto: total ? undefined : monto,
      });
    }
  } catch (e) {
    if (esFaltaDeSaldo(e)) {
      const f = await deps.db.rpc("registrar_devolucion", {
        p_devolucion: d.id,
        p_estado: "fallo_saldo",
        p_mp_devolucion_id: null,
      });
      return f.error
        ? { ok: false, error: "base" }
        : { ok: true, estado: "fallo_saldo", mpDevolucionId: null };
    }
    registrarFallaDelMedio("devolver", deps.devolver.cuenta, e, {
      devolucionId: d.id,
    });
    // 007: cada falla suma un intento; al tope (o si el pago ya no está aprobado) la base la pasa a `fallo_medio`,
    // visible para la app, en vez de quedar `pedida` para siempre.
    await deps.db.rpc("anotar_falla_de_devolucion", { p_devolucion: d.id });
    return { ok: false, error: "medio" };
  }
  const h = await deps.db.rpc("registrar_devolucion", {
    p_devolucion: d.id,
    p_estado: "hecha",
    p_mp_devolucion_id: r.mpDevolucionId,
  });
  if (h.error) return { ok: false, error: "base" };
  return { ok: true, estado: "hecha", mpDevolucionId: r.mpDevolucionId };
}

export type ResultadoReintentos = {
  revisadas: number;
  hechas: number;
  sinSaldo: number;
  /** Siguen pedidas (Mercado Pago volvió a fallar): salen en la vuelta siguiente. */
  pendientes: number;
  errorDeBase: string | null;
};

/**
 * Reintenta las devoluciones de la cuenta que siguen `pedida` hace más de un minuto (`cobros.devoluciones_pendientes`):
 * Mercado Pago falló o no contestó. Con el mismo id de devolución como clave, no devuelve dos veces. La llama la tarea
 * de cada 5 minutos. Nunca tira.
 */
export async function reintentarDevoluciones(
  deps: { db: BaseDeServidor; devolver: Devolver },
  limite = 20,
): Promise<ResultadoReintentos> {
  const res: ResultadoReintentos = {
    revisadas: 0,
    hechas: 0,
    sinSaldo: 0,
    pendientes: 0,
    errorDeBase: null,
  };
  const { data, error } = await deps.db.rpc("devoluciones_pendientes", {
    p_cuenta: deps.devolver.cuenta,
    p_limite: limite,
  });
  if (error) return { ...res, errorDeBase: error.message.slice(0, 200) };
  for (const f of (Array.isArray(data) ? data : []) as { id: string }[]) {
    res.revisadas++;
    const r = await hacerDevolucion(deps, f.id);
    if (r.ok && r.estado === "hecha") res.hechas++;
    else if (r.ok) res.sinSaldo++;
    else res.pendientes++;
  }
  return res;
}
