import { createHmac } from "node:crypto";
import type { BaseDeServidor, RespuestaBase } from "../codigo/tipos";

/** Firma un aviso como Mercado Pago: HMAC-SHA256 de `id:<data.id en minúsculas>;request-id:<x-request-id>;ts:<ts>;`. */
export function firmar(
  dataId: string,
  requestId: string,
  ts: string,
  secreto: string,
): string {
  const v1 = createHmac("sha256", secreto)
    .update(`id:${dataId.toLowerCase()};request-id:${requestId};ts:${ts};`)
    .digest("hex");
  return `ts=${ts},v1=${v1}`;
}

export type Llamada = { funcion: string; args: Record<string, unknown> };

/** Base de mentira: anota cada llamada a una función y contesta lo que diga `responder`. `filas` alimenta los `from`. */
export function baseDeMentira(
  responder: (l: Llamada) => RespuestaBase = () => ({
    data: { resultado: "aplicado" },
    error: null,
  }),
  filas: Record<string, Record<string, unknown>[]> = {},
): BaseDeServidor & { llamadas: Llamada[] } {
  const llamadas: Llamada[] = [];
  return {
    llamadas,
    rpc(funcion, args = {}) {
      const l = { funcion, args };
      llamadas.push(l);
      return Promise.resolve(responder(l));
    },
    from(tabla) {
      return {
        select() {
          const filtros: [string, string][] = [];
          const f = {
            eq(c: string, v: string) {
              filtros.push([c, v]);
              return f;
            },
            maybeSingle() {
              const fila =
                (filas[tabla] ?? []).find((x) =>
                  filtros.every(([c, v]) => x[c] === v),
                ) ?? null;
              return Promise.resolve({ data: fila, error: null });
            },
          };
          return f;
        },
      };
    },
  };
}
