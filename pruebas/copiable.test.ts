import { readdirSync, readFileSync, statSync } from "node:fs";
import { join, relative, resolve } from "node:path";
import { describe, expect, it } from "vitest";

/**
 * El código del paquete se copia solo a otra app (DISENO §5.3, regla 9). Adaptado del módulo de origen
 * (LEEME, "De dónde sale"): a, b y d de §5.3; la e (compilarlo solo) es `probar-copia-codigo.mjs`.
 */
const RAIZ = resolve(__dirname, "..");
const CODIGO = join(RAIZ, "codigo");

function archivos(dir: string): string[] {
  return readdirSync(dir).flatMap((n) => {
    const p = join(dir, n);
    return statSync(p).isDirectory() ? archivos(p) : [p];
  });
}
const ts = archivos(CODIGO).filter((p) => p.endsWith(".ts"));
const sql = archivos(join(RAIZ, "base")).filter((p) => p.endsWith(".sql"));

describe("el código del paquete se copia solo", () => {
  it("hay código", () => expect(ts.length).toBeGreaterThanOrEqual(10));

  it("a. solo importa archivos de su carpeta y server-only, mercadopago, @supabase/supabase-js y node:*", () => {
    const permitidos =
      /^(server-only|mercadopago|@supabase\/supabase-js|node:[a-z_/]+)$/;
    for (const f of ts) {
      for (const m of readFileSync(f, "utf8").matchAll(
        /(?:import|export)[^"']*?from\s+["']([^"']+)["']|import\s+["']([^"']+)["']/g,
      )) {
        const mod = m[1] ?? m[2];
        if (mod.startsWith(".")) {
          expect(
            resolve(f, "..", mod).startsWith(CODIGO),
            `${relative(RAIZ, f)} importa ${mod}`,
          ).toBe(true);
        } else {
          expect(
            permitidos.test(mod),
            `${relative(RAIZ, f)} importa ${mod}`,
          ).toBe(true);
        }
      }
    }
  });

  it("b. ni el código ni los SQL nombran nada de una app (palabras completas)", () => {
    const prohibidas =
      /\b(cintia|ayurveda|alto perfil|profesional|plataforma|membres\w*|packs?|compras?|productos?|recetas?|mariana|entrenador\w*|trainers?|alumnos?)\b/i;
    for (const f of [...ts, ...sql]) {
      const m = prohibidas.exec(readFileSync(f, "utf8"));
      expect(m, `${relative(RAIZ, f)} nombra "${m?.[0]}"`).toBeNull();
    }
  });

  it("d. el código no lee variables de entorno: las credenciales las pasa la app", () => {
    for (const f of ts)
      expect(
        readFileSync(f, "utf8").includes("process.env"),
        relative(RAIZ, f),
      ).toBe(false);
  });
});
