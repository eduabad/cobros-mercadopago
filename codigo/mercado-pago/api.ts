import "server-only";
import { ErrorDelMedio, limpiarTexto } from "../motivo";

/**
 * Paquete de cobro · pedido directo a la API de Mercado Pago (para lo que la librería no cubre igual: débito automático,
 * sus cuotas y la devolución de una cuota). Tope de 10 s, sin reintentos, con clave para no duplicar cuando se pasa.
 * El error lleva solo el código HTTP y el mensaje corto de Mercado Pago, sin credenciales.
 */
const BASE = "https://api.mercadopago.com";

export async function pedirMp<T>(
  credencial: string,
  metodo: "GET" | "POST" | "PUT",
  ruta: string,
  cuerpo?: unknown,
  claveNoDuplicar?: string,
): Promise<T> {
  const cabeceras: Record<string, string> = {
    Authorization: `Bearer ${credencial}`,
    "Content-Type": "application/json",
  };
  if (claveNoDuplicar) cabeceras["X-Idempotency-Key"] = claveNoDuplicar;
  const r = await fetch(BASE + ruta, {
    method: metodo,
    headers: cabeceras,
    body: cuerpo === undefined ? undefined : JSON.stringify(cuerpo),
    signal: AbortSignal.timeout(10_000),
  });
  const texto = await r.text();
  let json: unknown = null;
  try {
    json = texto ? JSON.parse(texto) : null;
  } catch {
    json = null;
  }
  if (!r.ok) {
    const o = (json ?? {}) as {
      message?: unknown;
      error?: unknown;
      code?: unknown;
    };
    const mensaje =
      typeof o.message === "string" ? o.message : `HTTP ${r.status}`;
    throw new ErrorDelMedio(
      limpiarTexto(mensaje, [credencial]),
      {
        codigo:
          typeof o.code === "string"
            ? o.code.slice(0, 40)
            : typeof o.error === "string"
              ? o.error.slice(0, 40)
              : null,
      },
      r.status,
    );
  }
  return json as T;
}
