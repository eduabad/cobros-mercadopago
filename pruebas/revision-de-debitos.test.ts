import { describe, expect, it } from "vitest";
import type { Debito } from "../codigo/mercado-pago/debito";
import { ErrorDelMedio } from "../codigo/motivo";
import {
  cuotasPorAplicar,
  revisarDebitos,
  type FilaParaRevisar,
} from "../codigo/revision-de-debitos";
import type { ResultadoCuota, ResultadoDebito } from "../codigo/tipos";
import { baseDeMentira, type Llamada } from "./ayuda";

function cuota(
  id: string,
  sus: string,
  estado: ResultadoCuota["estado"] = "aprobado",
): ResultadoCuota {
  return {
    mpSuscripcionId: sus,
    mpCuotaId: id,
    mpPagoId: `MP-${id}`,
    estadoMedio: "processed",
    detalleMedio: null,
    estado,
    monto: 1500,
    moneda: "ARS",
    aprobadoEl: estado === "aprobado" ? "2026-12-09T10:00:00.000Z" : null,
  };
}

function enMp(
  sus: string,
  estado: ResultadoDebito["estado"],
  monto = 1500,
): ResultadoDebito {
  return {
    mpSuscripcionId: sus,
    referencia: null,
    estadoMedio: String(estado),
    estado,
    monto,
    moneda: "ARS",
    paginaUrl: null,
    proximoCobro: null,
  };
}

/** Mercado Pago de mentira: cada débito con su estado y sus cuotas; `falla` tira al consultar ese débito. */
function debito(
  datos: Record<string, { d: ResultadoDebito; cuotas: ResultadoCuota[] }>,
  falla: Record<string, unknown> = {},
) {
  const consultas: string[] = [];
  const d = {
    cuenta: "cuenta_a",
    consultas,
    async consultar(id: string) {
      consultas.push(`debito:${id}`);
      if (falla[id]) throw falla[id];
      return datos[id].d;
    },
    async cuotas(id: string) {
      consultas.push(`cuotas:${id}`);
      if (falla[id]) throw falla[id];
      return datos[id].cuotas;
    },
  };
  return d as unknown as Debito & { consultas: string[] };
}

function fila(
  sus: string,
  cambios: Partial<FilaParaRevisar> = {},
): FilaParaRevisar {
  return {
    mp_suscripcion_id: sus,
    estado: "activo",
    monto: 1500,
    con_pedido: false,
    cuotas_conocidas: {},
    ...cambios,
  };
}

/** La base: la lista; `aplicar_pago` contesta `aplicado` la primera vez y `repetido` después; lo demás, `otras`. */
function base(
  lista: FilaParaRevisar[] | null,
  otras: (l: Llamada) => { data: unknown; error: { message: string } | null } | null = () => null,
) {
  const aplicados = new Set<string>();
  return baseDeMentira((l) => {
    if (l.funcion === "debitos_para_revisar")
      return lista
        ? { data: lista, error: null }
        : { data: null, error: { message: "caída" } };
    const o = otras(l);
    if (o) return o;
    if (l.funcion === "aplicar_pago") {
      const id = String(l.args.p_mp_pago_id);
      const ya = aplicados.has(id);
      aplicados.add(id);
      return {
        data: { resultado: ya ? "repetido" : "aplicado" },
        error: null,
      };
    }
    if (l.funcion === "registrar_debito_revisado")
      return { data: "anotado", error: null };
    return { data: null, error: null };
  });
}

const funciones = (db: { llamadas: Llamada[] }) =>
  db.llamadas.map((l) => l.funcion);

describe("revisión diaria de los débitos", () => {
  it("aplica una cuota que no llegó por aviso, con la cuenta del débito y lo consultado, y la marca revisada", async () => {
    const db = base([fila("SUS1")]);
    const mp = debito({
      SUS1: { d: enMp("SUS1", "activo"), cuotas: [cuota("1", "SUS1"), cuota("2", "SUS1")] },
    });
    const r = await revisarDebitos({ db, debito: mp });
    expect(r).toMatchObject({
      errorDeBase: false,
      revisados: 1,
      cuotasAplicadas: 2,
      estadosAnotados: 0,
      fallas: 0,
      sinRevisar: 0,
    });
    const aplicar = db.llamadas.filter((l) => l.funcion === "aplicar_pago");
    expect(
      aplicar.map((l) => [
        l.args.p_cuenta,
        l.args.p_mp_pago_id,
        l.args.p_mp_suscripcion_id,
        l.args.p_origen,
      ]),
    ).toEqual([
      ["cuenta_a", "MP-1", "SUS1", "consulta"],
      ["cuenta_a", "MP-2", "SUS1", "consulta"],
    ]);
    expect(db.llamadas[0]).toEqual({
      funcion: "debitos_para_revisar",
      args: { p_cuenta: "cuenta_a", p_dias_cancelado: 40 },
    });
    expect(funciones(db).at(-1)).toBe("debito_revisado");
  });

  it("las cuotas que la base ya tiene con el mismo estado no se mandan; con otro estado (devuelta), sí", async () => {
    const db = base([
      fila("SUS1", { cuotas_conocidas: { "MP-1": "aprobado", "MP-2": "aprobado" } }),
    ]);
    const mp = debito({
      SUS1: {
        d: enMp("SUS1", "activo"),
        cuotas: [cuota("1", "SUS1"), cuota("2", "SUS1", "devuelto")],
      },
    });
    await revisarDebitos({ db, debito: mp });
    const aplicar = db.llamadas.filter((l) => l.funcion === "aplicar_pago");
    expect(aplicar.map((l) => [l.args.p_mp_pago_id, l.args.p_estado])).toEqual([
      ["MP-2", "devuelto"],
    ]);
  });

  it("solo las cuotas de ese débito; un rechazo anterior a una cuota aprobada no se anota", () => {
    const f = fila("SUS1");
    const lista = cuotasPorAplicar(f, [
      cuota("10", "SUS1", "rechazado"),
      cuota("11", "SUS1"),
      cuota("12", "OTRO"),
      cuota("13", ""),
      { ...cuota("14", "SUS1"), estado: null },
    ]);
    expect(lista.map((c) => [c.mpCuotaId, c.mpSuscripcionId])).toEqual([
      ["11", "SUS1"],
      ["13", "SUS1"],
    ]);
    expect(
      cuotasPorAplicar(f, [cuota("10", "SUS1"), cuota("11", "SUS1", "rechazado")]).map(
        (c) => c.mpCuotaId,
      ),
    ).toEqual(["10", "11"]);
  });

  it("primero las cuotas y después el estado: una baja hecha desde Mercado Pago se copia por la base con la fila bloqueada", async () => {
    const db = base([fila("SUS1")]);
    const mp = debito({
      SUS1: { d: enMp("SUS1", "cancelado"), cuotas: [cuota("1", "SUS1")] },
    });
    const r = await revisarDebitos({ db, debito: mp });
    expect(r.estadosAnotados).toBe(1);
    expect(funciones(db)).toEqual([
      "debitos_para_revisar",
      "aplicar_pago",
      "registrar_debito_revisado",
      "debito_revisado",
    ]);
    const reg = db.llamadas.find((l) => l.funcion === "registrar_debito_revisado");
    expect(reg?.args).toEqual({
      p_cuenta: "cuenta_a",
      p_mp_suscripcion_id: "SUS1",
      p_monto: 1500,
      p_estado: "cancelado",
    });
  });

  it("si el estado y el monto no cambiaron, no anota nada del débito", async () => {
    const db = base([fila("SUS1", { estado: "pausado" })]);
    const mp = debito({ SUS1: { d: enMp("SUS1", "pausado"), cuotas: [] } });
    const r = await revisarDebitos({ db, debito: mp });
    expect(r.estadosAnotados).toBe(0);
    expect(funciones(db)).not.toContain("registrar_debito_revisado");
  });

  it("con un pedido en la cola o cancelado en la base no consulta el estado, pero sí revisa las cuotas", async () => {
    const db = base([
      fila("SUS1", { con_pedido: true }),
      fila("SUS2", { estado: "cancelado" }),
    ]);
    const mp = debito({
      SUS1: { d: enMp("SUS1", "pausado"), cuotas: [cuota("1", "SUS1")] },
      SUS2: { d: enMp("SUS2", "activo"), cuotas: [cuota("2", "SUS2")] },
    });
    const r = await revisarDebitos({ db, debito: mp }, { enParalelo: 1 });
    expect(mp.consultas).toEqual(["cuotas:SUS1", "cuotas:SUS2"]);
    expect(r).toMatchObject({ revisados: 2, estadosAnotados: 0, cuotasAplicadas: 2 });
  });

  it("si la base saltea el estado (cancelado o con pedido en ese momento), no lo cuenta como anotado", async () => {
    const db = base([fila("SUS1")], (l) =>
      l.funcion === "registrar_debito_revisado" ? { data: "salteado", error: null } : null,
    );
    const mp = debito({ SUS1: { d: enMp("SUS1", "pausado"), cuotas: [] } });
    const r = await revisarDebitos({ db, debito: mp });
    expect(r).toMatchObject({ estadosAnotados: 0, fallas: 0, revisados: 1 });
  });

  it("una cuota que falla no frena a las demás ni a otros débitos, y el débito queda sin marcar como revisado", async () => {
    const db = base([fila("SUS1"), fila("SUS2")], (l) =>
      l.funcion === "aplicar_pago" && l.args.p_mp_pago_id === "MP-1"
        ? { data: null, error: { message: "gancho" } }
        : null,
    );
    const mp = debito({
      SUS1: { d: enMp("SUS1", "activo"), cuotas: [cuota("1", "SUS1"), cuota("2", "SUS1")] },
      SUS2: { d: enMp("SUS2", "activo"), cuotas: [cuota("3", "SUS2")] },
    });
    const r = await revisarDebitos({ db, debito: mp }, { enParalelo: 1 });
    expect(r).toMatchObject({ revisados: 2, fallas: 1, cuotasAplicadas: 2 });
    const marcados = db.llamadas
      .filter((l) => l.funcion === "debito_revisado")
      .map((l) => l.args.p_mp_suscripcion_id);
    expect(marcados).toEqual(["SUS2"]);
  });

  it("un débito que falla en Mercado Pago no frena a los demás; un 404 deja el rastro una vez", async () => {
    const db = base([fila("SUS1"), fila("SUS2"), fila("SUS3")]);
    const mp = debito(
      {
        SUS2: { d: enMp("SUS2", "activo"), cuotas: [cuota("2", "SUS2")] },
        SUS3: { d: enMp("SUS3", "activo"), cuotas: [] },
      },
      { SUS1: new ErrorDelMedio("no existe", {}, 404), SUS3: new Error("se cortó") },
    );
    const r = await revisarDebitos({ db, debito: mp }, { enParalelo: 1 });
    expect(r).toMatchObject({ revisados: 1, fallas: 2, cuotasAplicadas: 1, sinRevisar: 0 });
    const errores = db.llamadas.filter((l) => l.funcion === "registrar_error");
    expect(errores.map((l) => l.args)).toEqual([
      { p_cuenta: "cuenta_a", p_origen: "consulta", p_mp_ref: "SUS1", p_detalle: "http_404" },
    ]);
  });

  it("una cuota que la base deja para revisar se cuenta aparte", async () => {
    const db = base([fila("SUS1")], (l) =>
      l.funcion === "aplicar_pago"
        ? { data: { resultado: "para_revisar" }, error: null }
        : null,
    );
    const mp = debito({ SUS1: { d: enMp("SUS1", "activo"), cuotas: [cuota("1", "SUS1")] } });
    const r = await revisarDebitos({ db, debito: mp });
    expect(r).toMatchObject({ cuotasAplicadas: 0, cuotasParaRevisar: 1 });
  });

  it("si la base no da la lista, no consulta a Mercado Pago y lo avisa", async () => {
    const db = base(null);
    const mp = debito({});
    const r = await revisarDebitos({ db, debito: mp });
    expect(r.errorDeBase).toBe(true);
    expect(mp.consultas).toEqual([]);
  });

  it("respeta el orden de la base y corta al llegar al tiempo máximo", async () => {
    const lista = ["SUS1", "SUS2", "SUS3"].map((s) => fila(s));
    const db = base(lista);
    const mp = debito(
      Object.fromEntries(
        lista.map((f) => [f.mp_suscripcion_id, { d: enMp(f.mp_suscripcion_id, "activo"), cuotas: [] }]),
      ),
    );
    let t = 0;
    const r = await revisarDebitos(
      { db, debito: mp },
      { enParalelo: 1, maxMs: 15, ahora: () => (t += 6) - 6 },
    );
    expect(r).toMatchObject({ revisados: 2, sinRevisar: 1 });
    expect(mp.consultas.filter((c) => c.startsWith("cuotas"))).toEqual(["cuotas:SUS1", "cuotas:SUS2"]);
  });
});

describe("cuotas de un débito: páginas de Mercado Pago", () => {
  async function conRespuestas(paginas: unknown[]) {
    const { crearDebito } = await import("../codigo/mercado-pago/debito");
    const pedidas: string[] = [];
    const original = globalThis.fetch;
    globalThis.fetch = (async (url: string) => {
      pedidas.push(String(url));
      const cuerpo = paginas[Math.min(pedidas.length - 1, paginas.length - 1)];
      return new Response(JSON.stringify(cuerpo), { status: 200 });
    }) as typeof fetch;
    try {
      const d = crearDebito({ codigo: "cuenta_a", credencial: "cred-de-prueba", claveAvisos: "clave" });
      return { cuotas: await d.cuotas("SUS1"), pedidas };
    } finally {
      globalThis.fetch = original;
    }
  }
  const c = (id: number) => ({ id, preapproval_id: "SUS1", payment: { id: id * 10, status: "approved" } });

  it("si hay más cuotas que las que vinieron, pide las páginas siguientes", async () => {
    const r = await conRespuestas([
      { results: [c(1), c(2)], paging: { total: 3 } },
      { results: [c(3)], paging: { total: 3 } },
    ]);
    expect(r.cuotas.map((x) => x.mpCuotaId)).toEqual(["1", "2", "3"]);
    expect(r.pedidas[1]).toContain("&offset=2");
  });

  it("sin paging pide una sola vez; si Mercado Pago repite la página, corta", async () => {
    expect((await conRespuestas([{ results: [c(1)] }])).pedidas).toHaveLength(1);
    const r = await conRespuestas([{ results: [c(1)], paging: { total: 5 } }]);
    expect(r.pedidas).toHaveLength(2);
    expect(r.cuotas.map((x) => x.mpCuotaId)).toEqual(["1"]);
  });
});
