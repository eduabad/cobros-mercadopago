// Prueba de que la base del paquete se copia sola (DISENO.md §5.3, controles b, c y f).
//   node paquetes/cobros-mercadopago/pruebas/probar-copia-base.mjs <archivo de salida.sql>
// b. Ni los SQL de base/ nombran nada de una app (palabras completas, sin mayúsculas ni tildes).
// c. Todo lo que definen base/001 a 007 vive en cobros, cobros_privado o cobros_ganchos (salvo el disparador sobre
//    auth.users, que es del paquete y lleva su nombre).
// f. Arma base/001 a 007 + pruebas-paquete.sql con los esquemas renombrados (zz_copia_cobros...) en el archivo de salida,
//    para correrlo en cualquier base: es una sola transacción que se deshace sola al final (el resultado sale como error).
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const aqui = path.dirname(fileURLToPath(import.meta.url));
const base = path.join(aqui, "..", "base");
const archivos = ["001-esquemas-y-tablas.sql", "002-funciones.sql", "003-ganchos.sql", "004-abonos.sql", "005-permisos.sql",
  "006-abonos-servidor.sql", "007-revision.sql", "008-revision-diaria.sql"];
const pruebas = "pruebas-paquete.sql";
const leer = (f) => fs.readFileSync(path.join(base, f), "utf8");
let ok = true;
const control = (nombre, bien, detalle = "") => {
  console.log((bien ? "BIEN " : "MAL  ") + nombre + (detalle ? " · " + detalle : ""));
  if (!bien) ok = false;
};

// ---------------------------------------------------------------- b. palabras de una app
const prohibidas = ["cintia", "ayurveda", "alto perfil", "alto_perfil", "profesional", "plataforma", "membres\\w*", "pack",
  "packs", "compra", "compras", "comprar", "producto", "productos", "receta", "recetas", "mariana", "entrenador\\w*",
  "trainer\\w*", "alumno\\w*"];
const sinTildes = (s) => s.normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase();
const re = new RegExp("\\b(" + prohibidas.join("|") + ")\\b", "g");
for (const f of [...archivos, pruebas]) {
  const hallados = [];
  sinTildes(leer(f)).split("\n").forEach((l, i) => {
    for (const m of l.matchAll(re)) hallados.push(`l.${i + 1} "${m[0]}"`);
  });
  control(`b. ${f} sin palabras de una app`, hallados.length === 0, hallados.slice(0, 10).join(", "));
}

// ---------------------------------------------------------------- c. todo en los 3 esquemas del paquete
const esquemas = /^(cobros|cobros_privado|cobros_ganchos)\./;
for (const f of archivos) {
  const fuera = [];
  const txt = leer(f).replace(/--.*$/gm, "");
  const defs = txt.matchAll(/\bcreate\s+(?:or\s+replace\s+)?(?:unique\s+)?(table|function|index|view|type|sequence|policy|trigger|schema)\s+(?:if\s+not\s+exists\s+)?([a-z_][a-z0-9_.]*)(?:\s+on\s+([a-z_][a-z0-9_.]*))?/gi);
  for (const m of defs) {
    const [, tipo, nombre, sobre] = m;
    const t = tipo.toLowerCase();
    if (t === "schema") { if (!/^cobros(_privado|_ganchos)?$/.test(nombre)) fuera.push(`${t} ${nombre}`); continue; }
    if (t === "index" || t === "policy") { if (!esquemas.test(sobre || "")) fuera.push(`${t} ${nombre} on ${sobre}`); continue; }
    if (t === "trigger") {
      const tabla = (txt.slice(m.index).match(/^[\s\S]*?\bon\s+([a-z_][a-z0-9_.]*)/i) || [])[1] || "";
      if (!esquemas.test(tabla) && !(tabla === "auth.users" && /^cobros_/.test(nombre))) fuera.push(`${t} ${nombre} on ${tabla}`);
      continue;
    }
    if (!esquemas.test(nombre)) fuera.push(`${t} ${nombre}`);
  }
  const alters = [...txt.matchAll(/\balter\s+table\s+([a-z_][a-z0-9_.]*)/gi)].map((m) => m[1]).filter((n) => !esquemas.test(n));
  control(`c. ${f}: todo vive en los esquemas del paquete`, fuera.length === 0 && alters.length === 0, [...fuera, ...alters].join(", "));
}

// ---------------------------------------------------------------- f. copia con los esquemas renombrados
const salida = process.argv[2];
if (salida) {
  const renombrar = (s) => s.split("cobros").join("zz_copia_cobros");
  const sql = "begin;\n" + archivos.map((f) => renombrar(leer(f))).join("\n\n") + "\n\n" + renombrar(leer(pruebas));
  fs.writeFileSync(salida, sql);
  control("f. copia armada con los esquemas zz_copia_cobros*", !/(^|[^_])cobros(?!_|\w)/.test(sql.replace(/zz_copia_cobros/g, "")),
    salida + " (" + sql.split("\n").length + " líneas)");
}
console.log(ok ? "TODO BIEN" : "HAY CONTROLES MAL");
process.exit(ok ? 0 : 1);
