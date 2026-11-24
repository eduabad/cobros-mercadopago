import "server-only";
import {
  InvalidWebhookSignatureError,
  WebhookSignatureValidator,
} from "mercadopago";

/**
 * Paquete de cobro (copiado tal cual del módulo de origen; ver LEEME, "De dónde sale").
 * Mercado Pago: validación de la firma `x-signature` de los avisos de Mercado Pago.
 *
 * Usa el validador oficial de la librería (`WebhookSignatureValidator`, mercadopago 3.6.1: HMAC-SHA256 del manifiesto
 * `id:<data.id>;request-id:<x-request-id>;ts:<ts>;`, comparación en tiempo constante). Dos agregados nuestros:
 * - `data.id` va en minúsculas: la documentación de avisos de Checkout Pro con Orders lo pide ("ORD01JQ4S4KY8HWQ6NA5PXB65B3D3
 *   must be used as ord01jq4s4ky8hwq6na5pxb65b3d3") y la librería no lo convierte sola.
 * - La antigüedad la calculamos acá y no con `toleranceSeconds` de la librería: la documentación dice que `ts` viene en
 *   milisegundos (ejemplo `ts=1742505638683`), pero los avisos reales de la etapa 1 (01/11/2026) lo trajeron en segundos.
 *   Se detecta la unidad por el tamaño, así sirve con las dos.
 * Sin clave secreta cargada se rechaza todo (nunca se valida con una clave vacía).
 */

export type MotivoRechazo =
  | "SinClaveSecreta"
  | "SinDataId"
  | "TsFueraDeTolerancia"
  | "FirmaInvalida"
  | `Libreria:${string}`;

export type ResultadoFirma =
  | { ok: true; ts: string; unidadTs: "ms" | "s"; antiguedadSeg: number }
  | { ok: false; motivo: MotivoRechazo; ts?: string; antiguedadSeg?: number };

export type DatosFirma = {
  xSignature: string | null | undefined;
  xRequestId: string | null | undefined;
  dataId: string | null | undefined;
  secreto: string | null | undefined;
  /** Si se pasa, rechaza avisos con `ts` más viejo (o más adelantado) que esto. */
  toleranciaSeg?: number;
  ahoraMs?: number;
};

/** `ts` de más de 12 dígitos = milisegundos (1e11 s sería el año 5138). */
export function antiguedadDeTs(
  ts: string,
  ahoraMs: number,
): { unidadTs: "ms" | "s"; antiguedadSeg: number } {
  const n = Number(ts);
  const unidadTs = n > 1e11 ? "ms" : "s";
  const tsMs = unidadTs === "ms" ? n : n * 1000;
  return { unidadTs, antiguedadSeg: Math.round((ahoraMs - tsMs) / 100) / 10 };
}

function tsDeCabecera(
  xSignature: string | null | undefined,
): string | undefined {
  if (!xSignature) return undefined;
  // Igual que la librería: las partes sin valor se ignoran y, si `ts` viniera repetido, vale el último con valor
  // (etapa 4, B1: con `ts=1,ts=` la librería firmaba con 1 y acá quedaba vacío, sin control de antigüedad).
  let ts: string | undefined;
  for (const parte of xSignature.split(",")) {
    const i = parte.indexOf("=");
    if (i === -1) continue;
    const valor = parte.slice(i + 1).trim();
    if (valor && parte.slice(0, i).trim().toLowerCase() === "ts") ts = valor;
  }
  return ts && /^\d+$/.test(ts) ? ts : undefined;
}

export function validarFirmaMercadoPago(d: DatosFirma): ResultadoFirma {
  const ahoraMs = d.ahoraMs ?? Date.now();
  const secreto = d.secreto?.trim();
  if (!secreto) return { ok: false, motivo: "SinClaveSecreta" };
  const dataId = d.dataId?.trim();
  if (!dataId) return { ok: false, motivo: "SinDataId" };

  try {
    WebhookSignatureValidator.validate({
      xSignature: d.xSignature,
      xRequestId: d.xRequestId,
      dataId: dataId.toLowerCase(),
      secret: secreto,
    });
  } catch (e) {
    if (e instanceof InvalidWebhookSignatureError) {
      const ts = e.timestamp;
      const motivo: MotivoRechazo =
        e.reason === "SignatureMismatch"
          ? "FirmaInvalida"
          : `Libreria:${e.reason}`;
      return ts
        ? {
            ok: false,
            motivo,
            ts,
            antiguedadSeg: antiguedadDeTs(ts, ahoraMs).antiguedadSeg,
          }
        : { ok: false, motivo };
    }
    throw e;
  }

  // La librería aceptó; igual, sin un `ts` leído acá o con una antigüedad que no es un número, se rechaza (B1).
  const ts = tsDeCabecera(d.xSignature);
  if (!ts) return { ok: false, motivo: "TsFueraDeTolerancia" };
  const { unidadTs, antiguedadSeg } = antiguedadDeTs(ts, ahoraMs);
  if (!Number.isFinite(antiguedadSeg))
    return { ok: false, motivo: "TsFueraDeTolerancia", ts };
  if (
    d.toleranciaSeg !== undefined &&
    Math.abs(antiguedadSeg) > d.toleranciaSeg
  ) {
    return { ok: false, motivo: "TsFueraDeTolerancia", ts, antiguedadSeg };
  }
  return { ok: true, ts, unidadTs, antiguedadSeg };
}
