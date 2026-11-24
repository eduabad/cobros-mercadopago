import "server-only";
import { createHash, timingSafeEqual } from "node:crypto";
import { armarCuentas, type PiezasDeCuenta } from "@cobros/cuentas";
import type { LimiteDeIntentos } from "@cobros/tipos";

/**
 * App de ejemplo · lo que la app le pasa al paquete: las cuentas que cobran, con su credencial y su clave de avisos
 * leídas de SUS variables (el paquete no lee el entorno), y el límite de intentos para los avisos sin firma.
 * Una sola cuenta, "principal" (la misma que cargó `base/mi-app.sql` en cobros.cuentas).
 */
let cuentas: ((codigo: string) => PiezasDeCuenta) | null = null;

export function cuenta(codigo = "principal"): PiezasDeCuenta {
  if (!cuentas) {
    cuentas = armarCuentas([
      {
        codigo: "principal",
        credencial: process.env.MP_ACCESS_TOKEN ?? "",
        claveAvisos: process.env.MP_WEBHOOK_SECRET ?? "",
      },
    ]);
  }
  return cuentas(codigo);
}

/** Límite simple en memoria (por instancia del servidor). Una app en producción puede usar uno compartido. */
const intentos = new Map<string, number[]>();
export const limiteEnMemoria: LimiteDeIntentos = async (
  accion,
  clave,
  max,
  ventanaSeg,
) => {
  const k = `${accion}:${clave}`;
  const ahora = Date.now();
  const lista = (intentos.get(k) ?? []).filter(
    (t) => ahora - t < ventanaSeg * 1000,
  );
  lista.push(ahora);
  intentos.set(k, lista);
  return lista.length > max ? "Demasiados intentos." : null;
};

/** Las tareas automáticas llegan con `Authorization: Bearer <CRON_SECRET>` (Vercel Cron o pg_net). */
export function esLaTarea(request: Request): boolean {
  const secreto = process.env.CRON_SECRET;
  if (!secreto) return false;
  // Comparación en tiempo constante, sobre los resúmenes (siempre del mismo largo).
  const resumen = (t: string) => createHash("sha256").update(t).digest();
  return timingSafeEqual(
    resumen(request.headers.get("authorization") ?? ""),
    resumen(`Bearer ${secreto}`),
  );
}
