// Prueba de que el código del paquete se copia solo (DISENO §5.3 e; molde: scripts/probar-copia-cobros.mjs del módulo de
// origen). Copia `codigo/` a una carpeta aparte, sin nada de la app, y la compila sola con TypeScript estricto.
// Necesita las dependencias del paquete instaladas en la app (mercadopago, server-only, @supabase/supabase-js).
// Uso, desde la raíz de la app: node paquetes/cobros-mercadopago/pruebas/probar-copia-codigo.mjs
import { execFileSync } from "node:child_process";
import { cpSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const PAQUETE = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const APP = process.cwd();
// La copia va dentro de la app (en una carpeta temporal) solo para encontrar node_modules subiendo carpetas.
const destino = mkdtempSync(join(APP, ".copia-cobros-"));
try {
  cpSync(join(PAQUETE, "codigo"), join(destino, "codigo"), { recursive: true });
  writeFileSync(
    join(destino, "tsconfig.json"),
    JSON.stringify({
      compilerOptions: {
        target: "ES2022",
        lib: ["ES2022", "DOM"],
        module: "esnext",
        moduleResolution: "bundler",
        strict: true,
        noEmit: true,
        skipLibCheck: true,
        types: ["node"],
        noUnusedLocals: true,
        noUnusedParameters: true,
        noImplicitReturns: true,
      },
      include: ["codigo/**/*.ts"],
    }),
  );
  execFileSync(process.execPath, [join(APP, "node_modules", "typescript", "bin", "tsc"), "-p", destino], { stdio: "inherit" });
  console.log("Bien: el código del paquete compila solo, copiado fuera de la app.");
} catch {
  console.log("FALLA: el código del paquete no compila solo.");
  process.exitCode = 1;
} finally {
  rmSync(destino, { recursive: true, force: true });
}
