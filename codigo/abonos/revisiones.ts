import { mensajeDeError } from "../motivo";
import type { BaseDeServidor } from "../tipos";

/**
 * Paquete de cobro · pagos para revisar (aprobados que no se sumaron: de un abono o de un objeto). La base deja una fila
 * por pago y motivo en `cobros.revisiones`; acá se reclaman (`cobros.reclamar_revisiones`), se le pasan a la app para
 * que avise (a quien administra, por correo o como quiera) y se confirman (`confirmar_revision`) o, si su aviso falló,
 * se sueltan (`soltar_revision`) para la vuelta siguiente. Un reclamo que nadie confirmó vuelve a salir a los 15 minutos.
 */

export type Revision = {
  revision_id: string;
  pago_id: string;
  pagador_id: string | null;
  cuenta: string;
  motivo: string;
  mp_ref: string | null;
  monto: number | string | null;
  moneda: string | null;
  monto_pago: number | string;
  pago_creado_en: string;
  creada_en: string;
};

export type ResultadoRevisiones = {
  avisadas: number;
  soltadas: number;
  errorDeBase: string | null;
};

export async function avisarRevisiones(
  db: BaseDeServidor,
  avisar: (r: Revision) => Promise<void>,
  limite = 20,
): Promise<ResultadoRevisiones> {
  const res: ResultadoRevisiones = {
    avisadas: 0,
    soltadas: 0,
    errorDeBase: null,
  };
  const { data, error } = await db.rpc("reclamar_revisiones", {
    p_limite: limite,
  });
  if (error) return { ...res, errorDeBase: error.message.slice(0, 200) };
  for (const r of (Array.isArray(data) ? data : []) as Revision[]) {
    let ok = true;
    try {
      await avisar(r);
    } catch (e) {
      ok = false;
      console.error(
        "[cobros] falló el aviso de una revisión",
        JSON.stringify({ revision: r.revision_id, error: mensajeDeError(e) }),
      );
    }
    const c = await db.rpc(ok ? "confirmar_revision" : "soltar_revision", {
      p_revision: r.revision_id,
    });
    if (c.error) res.errorDeBase = c.error.message.slice(0, 200);
    else if (ok) res.avisadas++;
    else res.soltadas++;
  }
  return res;
}
