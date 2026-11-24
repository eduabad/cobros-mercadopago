"use server";

import { createServerClient } from "@supabase/ssr";
import type { BaseDeServidor } from "@cobros/tipos";
import { cookies } from "next/headers";
import { redirect } from "next/navigation";
import { baseDelServidor } from "../../lib/base";
import { cuenta } from "../../lib/cobros";
import { pagarCosa } from "../../lib/pagar";

/** App de ejemplo · la acción del botón "Pagar": abre el pago con la sesión de la persona y la manda a Mercado Pago. */
export async function pagar(cosaId: string): Promise<void> {
  const almacen = await cookies();
  const comoLaPersona = createServerClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL ?? "",
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY ?? "",
    {
      db: { schema: "mi_app" },
      cookies: {
        getAll: () => almacen.getAll(),
        setAll: () => undefined,
      },
    },
  ) as unknown as BaseDeServidor;
  const r = await pagarCosa(
    { comoLaPersona, db: baseDelServidor(), medio: cuenta("principal").medio },
    cosaId,
    process.env.NEXT_PUBLIC_SITIO_URL ?? "",
  );
  if (!r.ok) redirect("/pagar/vuelta?error=1");
  redirect(r.paginaUrl);
}
