import type { SupabaseClient } from "@supabase/supabase-js";

/**
 * Paquete de cobro con Mercado Pago · las piezas que la app le pasa. El paquete no importa nada de la app ni lee
 * variables de entorno: recibe la base (con clave de servidor), las cuentas con sus credenciales y el límite de intentos.
 * Parte del módulo de origen (LEEME, "De dónde sale"), adaptado a la base del paquete
 * (`base/`, estados en castellano) y a varias cuentas que cobran.
 */

/**
 * Cliente de la base con clave de servidor apuntando al esquema `cobros` (Supabase:
 * `createClient(url, service_role, { db: { schema: "cobros" } })`). Con otra base Postgres se reemplaza su cliente y
 * se ajustan las llamadas de `servicio.ts`.
 */
// El esquema `cobros` no está en los tipos generados de ninguna app: se pide solo la forma que usa el paquete (la cumple
// el cliente de Supabase), sin tipos de tablas y sin `any`.
export type RespuestaBase = {
  data: unknown;
  error: { message: string } | null;
};
export type FiltroBase = {
  eq(columna: string, valor: string): FiltroBase;
  maybeSingle(): PromiseLike<RespuestaBase>;
};
export type BaseDeServidor = {
  rpc(
    funcion: string,
    argumentos?: Record<string, unknown>,
  ): PromiseLike<RespuestaBase>;
  from(tabla: string): { select(columnas: string): FiltroBase };
};
/** Para documentar qué cliente se espera; el paquete no lo usa directamente. */
export type ClienteSupabase = SupabaseClient;

/** Límite de intentos: devuelve un mensaje si se superó, o null si puede seguir. `clave` identifica quién pide. */
export type LimiteDeIntentos = (
  accion: string,
  clave: string,
  max: number,
  ventanaSeg: number,
) => Promise<string | null>;

/** Una cuenta que cobra (fila de `cobros.cuentas`) con su credencial y su clave de avisos. Las pasa la app. */
export type Cuenta = {
  /** Código de la cuenta en `cobros.cuentas` (una por cada cuenta de Mercado Pago que cobra). */
  codigo: string;
  /** Credencial (Access Token) de Mercado Pago de esa cuenta. Solo en el servidor. */
  credencial: string;
  /** Clave secreta de los avisos (webhooks) de esa cuenta. */
  claveAvisos: string;
};

/** Estados de un pago en la base del paquete (`cobros.pagos.estado`). */
export const ESTADOS_PAGO = [
  "pendiente",
  "aprobado",
  "rechazado",
  "devuelto",
  "contracargo",
  "vencido",
] as const;
export type EstadoPago = (typeof ESTADOS_PAGO)[number];

/** El estado que devolvió la base, controlado (null si no es uno del paquete). */
export function estadoPago(v: unknown): EstadoPago | null {
  return typeof v === "string" &&
    (ESTADOS_PAGO as readonly string[]).includes(v)
    ? (v as EstadoPago)
    : null;
}

/** Lo que dice Mercado Pago de un cobro puntual (una order), ya traducido. Nunca lleva datos de tarjeta ni del pagador. */
export type ResultadoDelMedio = {
  /** Id de la order. */
  mpOrderId: string;
  /** Id del pago de Mercado Pago dentro de la order (el último), si hay. */
  mpPagoId: string | null;
  /** Nuestra referencia (id de `cobros.pagos`), tal como la devolvió la consulta. */
  referencia: string | null;
  estadoMedio: string;
  detalleMedio: string | null;
  estado: EstadoPago;
  /** Devolución parcial: el pago sigue aprobado (la base no tiene ese estado); la app lo ve en las devoluciones. */
  devolucionParcial: boolean;
  /** Total del cobro (no lo pagado con interés). */
  monto: number | null;
  moneda: string | null;
  /** Cuándo aprobó Mercado Pago (ISO 8601), de la consulta con nuestra credencial. Solo en los aprobados. */
  aprobadoEl: string | null;
};

/** Lo que dice Mercado Pago de una cuota de un débito automático (authorized payment), ya traducido. */
export type ResultadoCuota = {
  mpSuscripcionId: string;
  /** Id de la cuota (authorized payment). */
  mpCuotaId: string;
  /** Id del pago de Mercado Pago de la cuota (null si todavía no se cobró). */
  mpPagoId: string | null;
  estadoMedio: string;
  detalleMedio: string | null;
  /** null: la cuota todavía no tiene un resultado que aplicar (programada). */
  estado: EstadoPago | null;
  monto: number | null;
  moneda: string | null;
  aprobadoEl: string | null;
};

/** Estado de un débito automático (suscripción sin plan) en la base (`cobros.debitos.estado`). */
export type EstadoDebito = "activo" | "pausado" | "cancelado";

/** Lo que dice Mercado Pago de un débito automático (preapproval), ya traducido. */
export type ResultadoDebito = {
  mpSuscripcionId: string;
  /** Nuestra referencia (el objeto de la app), tal como la devolvió la consulta. */
  referencia: string | null;
  estadoMedio: string;
  /** null: todavía pendiente de que la persona lo autorice (forma "con pago pendiente"). */
  estado: EstadoDebito | null;
  monto: number | null;
  moneda: string | null;
  /** Dirección de Mercado Pago para que la persona lo autorice (solo en la forma "con pago pendiente"). */
  paginaUrl: string | null;
  proximoCobro: string | null;
};

export type PaginaDePago = {
  mpOrderId: string;
  paginaUrl: string;
  venceEl: string;
};

/** Mercado Pago con la credencial de UNA cuenta. Lo arma `crearMedio(cuenta)`. */
export type MedioDePago = {
  cuenta: string;
  crearPagina(p: {
    referencia: string;
    monto: number;
    titulo: string;
    horas: number;
    vueltas: { aprobado: string; rechazado: string; pendiente: string };
  }): Promise<PaginaDePago>;
  consultar(mpOrderId: string): Promise<ResultadoDelMedio>;
  cancelar(mpOrderId: string): Promise<void>;
};

/** Resultados de `cobros.aplicar_pago` (base/002-funciones.sql). */
export const RESULTADOS_APLICAR = [
  "aplicado",
  "anotado",
  "repetido",
  "para_revisar",
  "rechazado",
  "pago_inexistente",
  "debito_inexistente",
  "debito_sin_objeto",
] as const;
export type ResultadoAplicar = {
  resultado: (typeof RESULTADOS_APLICAR)[number];
  motivo: string | null;
};

/** Lo que devolvió la base al aplicar, controlado (null si no es una respuesta conocida). */
export function resultadoAplicar(v: unknown): ResultadoAplicar | null {
  if (!v || typeof v !== "object") return null;
  const o = v as { resultado?: unknown; motivo?: unknown };
  if (
    typeof o.resultado !== "string" ||
    !(RESULTADOS_APLICAR as readonly string[]).includes(o.resultado)
  )
    return null;
  return {
    resultado: o.resultado as ResultadoAplicar["resultado"],
    motivo: typeof o.motivo === "string" ? o.motivo : null,
  };
}
