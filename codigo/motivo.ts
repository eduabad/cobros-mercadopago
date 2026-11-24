/**
 * Paquete de cobro · motivo de una falla de Mercado Pago, para el registro del servidor. Adaptado del módulo de origen (LEEME)
 * (`src/lib/cobros/motivo.ts`): en vez de leer `MP_ACCESS_TOKEN`, tapa las credenciales de TODAS las cuentas que la app
 * le pasó (`taparCredenciales`, lo llama `crearMedio`). Solo lo que sirve para encontrar la causa: tipo de error,
 * código HTTP, códigos y mensajes cortos de la API, el detalle propio y la causa de red. **Nunca** la credencial, el
 * cuerpo completo de la respuesta ni mails.
 */

/** Error propio del paquete con un detalle corto y sin datos personales para el registro. */
export class ErrorDelMedio extends Error {
  readonly detalle: Record<string, string | number | boolean | null>;
  readonly status?: number;
  constructor(
    mensaje: string,
    detalle: Record<string, string | number | boolean | null> = {},
    status?: number,
  ) {
    super(mensaje);
    this.name = "ErrorDelMedio";
    this.detalle = detalle;
    this.status = status;
  }
}

export type MotivoDelError = {
  tipo: string;
  http?: number;
  mensaje?: string;
  codigo?: string;
  causas?: string[];
  red?: string;
  detalle?: Record<string, string | number | boolean | null>;
};

const LARGO = 200;
/** Antes de buscar credenciales y mails, el texto se corta acá (un mensaje enorme no traba). */
const LARGO_A_LIMPIAR = 2000;

const credenciales = new Set<string>();

/** Suma credenciales a tapar en los registros (las de cada cuenta). */
export function taparCredenciales(valores: string[]): void {
  for (const v of valores) {
    const t = v?.trim();
    if (t && t.length >= 8) credenciales.add(t);
  }
}

export function credencialesATapar(): string[] {
  return [...credenciales];
}

/** Saca de un texto credenciales y mails, y lo corta. */
export function limpiarTexto(
  texto: string,
  secretos: string[] = credencialesATapar(),
): string {
  let t = texto.slice(0, LARGO_A_LIMPIAR);
  for (const s of secretos)
    if (s && s.length >= 8) t = t.split(s).join("[credencial]");
  t = t
    .replace(/Bearer\s+\S+/gi, "Bearer [credencial]")
    .replace(/\b(APP_USR|TEST)-[A-Za-z0-9_-]{8,}/g, "[credencial]")
    .replace(/[^\s@"'<>]+@[^\s@"'<>]+\.[A-Za-z]{2,}/g, "[mail]");
  return t.slice(0, LARGO);
}

/** Arma el motivo de una falla. Toma solo campos conocidos del error (nunca lo serializa entero). */
export function motivoDelError(e: unknown): MotivoDelError {
  const limpiar = (v: unknown) =>
    typeof v === "string" && v ? limpiarTexto(v) : undefined;
  if (!e || typeof e !== "object")
    return { tipo: typeof e, mensaje: limpiar(String(e)) };

  const o = e as {
    name?: unknown;
    status?: unknown;
    message?: unknown;
    error?: unknown;
    causes?: unknown;
    detalle?: unknown;
    __cause__?: unknown;
    cause?: unknown;
  };
  const m: MotivoDelError = {
    tipo: typeof o.name === "string" && o.name ? o.name.slice(0, 60) : "Error",
  };
  if (typeof o.status === "number" && o.status > 0) m.http = o.status;
  const mensaje = limpiar(o.message);
  if (mensaje) m.mensaje = mensaje;
  const codigo = limpiar(o.error);
  if (codigo) m.codigo = codigo;

  if (Array.isArray(o.causes) && o.causes.length) {
    m.causas = o.causes.slice(0, 5).map((c) => {
      if (!c || typeof c !== "object") return limpiarTexto(String(c));
      const k = c as {
        code?: unknown;
        description?: unknown;
        message?: unknown;
      };
      const partes = [k.code, k.description ?? k.message]
        .filter((x) => x !== undefined && x !== null)
        .map(String);
      return limpiarTexto(partes.join(": "));
    });
  }

  const causa = (o.__cause__ ?? o.cause) as
    { name?: unknown; code?: unknown; cause?: { code?: unknown } } | undefined;
  if (causa && typeof causa === "object") {
    const nombre = typeof causa.name === "string" ? causa.name : "";
    const codigoRed =
      typeof causa.code === "string"
        ? causa.code
        : typeof causa.cause?.code === "string"
          ? causa.cause.code
          : "";
    const red =
      nombre === "AbortError" || nombre === "TimeoutError"
        ? "tiempo agotado"
        : [nombre, codigoRed].filter(Boolean).join(" ");
    if (red) m.red = red.slice(0, 80);
  }

  if (o.detalle && typeof o.detalle === "object") {
    const d: Record<string, string | number | boolean | null> = {};
    for (const [k, v] of Object.entries(
      o.detalle as Record<string, unknown>,
    ).slice(0, 10)) {
      d[k.slice(0, 40)] =
        typeof v === "string"
          ? limpiarTexto(v)
          : typeof v === "number" || typeof v === "boolean" || v === null
            ? v
            : null;
    }
    m.detalle = d;
  }
  return m;
}

/** Deja en el registro del servidor la falla de Mercado Pago, con su motivo y sin secretos. */
export function registrarFallaDelMedio(
  operacion: string,
  cuenta: string,
  e: unknown,
  extra: Record<string, string> = {},
) {
  console.error(
    "[cobros] falló Mercado Pago",
    JSON.stringify({ operacion, cuenta, ...extra, ...motivoDelError(e) }),
  );
}

/** Mensaje de error legible para los registros, sin claves ni mails. */
export function mensajeDeError(e: unknown): string {
  if (e && typeof e === "object") {
    const o = e as { message?: unknown; status?: unknown; name?: unknown };
    const partes = [
      typeof o.status === "number" ? `HTTP ${o.status}` : null,
      typeof o.message === "string" ? o.message : null,
      typeof o.name === "string" ? o.name : null,
    ];
    const texto = partes.filter(Boolean).join(" · ");
    if (texto) return limpiarTexto(texto);
  }
  return limpiarTexto(String(e));
}
