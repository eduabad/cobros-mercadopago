import "server-only";
import { createClient } from "@supabase/supabase-js";
import type { BaseDeServidor } from "@cobros/tipos";

/**
 * App de ejemplo · la base con clave de servidor. `esquema` = "cobros" para el paquete, o el de la app ("mi_app") para
 * sus propias funciones de servidor. La clave de servidor vive solo en el servidor (nunca en el navegador).
 */
const clientes = new Map<string, BaseDeServidor>();

export function baseDelServidor(esquema = "cobros"): BaseDeServidor {
  const ya = clientes.get(esquema);
  if (ya) return ya;
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const clave = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !clave)
    throw new Error("Falta la configuración de la base en el servidor.");
  // El cliente de Supabase cumple la forma de BaseDeServidor (rpc y from/select/eq/maybeSingle).
  const db = createClient(url, clave, {
    db: { schema: esquema },
    auth: { persistSession: false, autoRefreshToken: false },
  }) as unknown as BaseDeServidor;
  clientes.set(esquema, db);
  return db;
}
