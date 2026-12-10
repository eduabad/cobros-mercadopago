import { describe, expect, it } from "vitest";
import {
  hacerDevolucion,
  reintentarDevoluciones,
} from "../codigo/devoluciones";
import type { Devolver } from "../codigo/mercado-pago/devolucion";
import {
  ErrorDelMedio,
  limpiarTexto,
  taparCredenciales,
} from "../codigo/motivo";
import { conPago, crearPaginaDePago, revisarPago } from "../codigo/servicio";
import type { MedioDePago, ResultadoDelMedio } from "../codigo/tipos";
import { baseDeMentira } from "./ayuda";

const DEV = "1a2b3c4d-0000-4000-8000-000000000001";
const PAGO = "1a2b3c4d-0000-4000-8000-000000000002";

function devolver(falla?: unknown): Devolver & { pedidos: unknown[] } {
  const pedidos: unknown[] = [];
  return {
    cuenta: "cuenta_a",
    pedidos,
    async deOrder(p) {
      pedidos.push({ tipo: "order", ...p });
      if (falla) throw falla;
      return { mpDevolucionId: "REF1", estadoMedio: "processed" };
    },
    async deCuota(p) {
      pedidos.push({ tipo: "cuota", ...p });
      if (falla) throw falla;
      return { mpDevolucionId: "999", estadoMedio: "approved" };
    },
  };
}

const filas = {
  devoluciones: [
    { id: DEV, cuenta: "cuenta_a", pago_id: PAGO, monto: 40, estado: "pedida" },
  ],
  pagos: [
    {
      id: PAGO,
      forma: "puntual",
      monto: 100,
      mp_order_id: "ORD1",
      mp_pago_id: "PAY1",
    },
  ],
};

describe("devoluciones", () => {
  it("usa el id de la devolución como clave para no duplicar y anota 'hecha'", async () => {
    const db = baseDeMentira(() => ({ data: null, error: null }), filas);
    const d = devolver();
    expect(await hacerDevolucion({ db, devolver: d }, DEV)).toEqual({
      ok: true,
      estado: "hecha",
      mpDevolucionId: "REF1",
    });
    expect(d.pedidos[0]).toMatchObject({
      tipo: "order",
      claveNoDuplicar: DEV,
      mpOrderId: "ORD1",
      mpPagoId: "PAY1",
      monto: 40,
    });
    expect(db.llamadas[0]).toMatchObject({
      funcion: "registrar_devolucion",
      args: { p_devolucion: DEV, p_estado: "hecha" },
    });
  });
  it("sin saldo: anota 'fallo_saldo'", async () => {
    const db = baseDeMentira(() => ({ data: null, error: null }), filas);
    const r = await hacerDevolucion(
      {
        db,
        devolver: devolver(new ErrorDelMedio("insufficient_amount", {}, 400)),
      },
      DEV,
    );
    expect(r).toEqual({
      ok: true,
      estado: "fallo_saldo",
      mpDevolucionId: null,
    });
  });
  it("007: Mercado Pago falla por otra causa: anota la falla (la base la pasa a fallo_medio al tope)", async () => {
    const db = baseDeMentira(() => ({ data: "pedida", error: null }), filas);
    const r = await hacerDevolucion(
      { db, devolver: devolver(new ErrorDelMedio("internal_error", {}, 500)) },
      DEV,
    );
    expect(r).toEqual({ ok: false, error: "medio" });
    expect(db.llamadas).toContainEqual(
      expect.objectContaining({
        funcion: "anotar_falla_de_devolucion",
        args: { p_devolucion: DEV },
      }),
    );
  });
  it("una devolución de otra cuenta no se hace", async () => {
    const db = baseDeMentira(() => ({ data: null, error: null }), {
      ...filas,
      devoluciones: [{ ...filas.devoluciones[0], cuenta: "cuenta_b" }],
    });
    const d = devolver();
    expect(await hacerDevolucion({ db, devolver: d }, DEV)).toEqual({
      ok: false,
      error: "no_encontrada",
    });
    expect(d.pedidos).toHaveLength(0);
  });
});

describe("revisar pago y página", () => {
  const r: ResultadoDelMedio = {
    mpOrderId: "ORD1",
    mpPagoId: null,
    referencia: PAGO,
    estadoMedio: "processed",
    detalleMedio: "accredited",
    estado: "aprobado",
    devolucionParcial: false,
    monto: 100,
    moneda: "ARS",
    aprobadoEl: null,
  };
  const medio = (cuenta: string): MedioDePago & { consultas: number } => {
    const m = {
      cuenta,
      consultas: 0,
      crearPagina: async () => ({
        mpOrderId: "ORD9",
        paginaUrl: "https://www.mercadopago.com.ar/checkout/x",
        venceEl: "2026-11-21T20:00:00Z",
      }),
      consultar: async () => {
        m.consultas++;
        return r;
      },
      cancelar: async () => {},
    };
    return m;
  };
  it("no consulta el pago de otra persona", async () => {
    const db = baseDeMentira(undefined, {
      pagos: [
        {
          id: PAGO,
          pagador_id: "dueno",
          cuenta: "cuenta_a",
          estado: "pendiente",
          mp_order_id: "ORD1",
          para_revisar: false,
        },
      ],
    });
    const m = medio("cuenta_a");
    expect(
      await revisarPago({ db, medio: m }, { pagadorId: "otra", pagoId: PAGO }),
    ).toEqual({ ok: false, error: "no_encontrado" });
    expect(m.consultas).toBe(0);
  });
  it("no consulta con la credencial de otra cuenta", async () => {
    const db = baseDeMentira(undefined, {
      pagos: [
        {
          id: PAGO,
          pagador_id: "dueno",
          cuenta: "cuenta_b",
          estado: "pendiente",
          mp_order_id: "ORD1",
          para_revisar: false,
        },
      ],
    });
    const m = medio("cuenta_a");
    expect(
      await revisarPago({ db, medio: m }, { pagadorId: "dueno", pagoId: PAGO }),
    ).toEqual({ ok: false, error: "no_encontrado" });
    expect(m.consultas).toBe(0);
  });
  it("crea la página y la guarda con registrar_order; las vueltas llevan el pago", async () => {
    const db = baseDeMentira(() => ({ data: null, error: null }));
    const res = await crearPaginaDePago(
      { db, medio: medio("cuenta_a") },
      {
        pago: PAGO,
        monto: 100,
        concepto: "x",
        titulo: "x",
        vueltas: {
          aprobado: "https://a/ok",
          rechazado: "https://a/no",
          pendiente: "https://a/p",
        },
      },
    );
    expect(res).toEqual({
      ok: true,
      paginaUrl: "https://www.mercadopago.com.ar/checkout/x",
      reusada: false,
    });
    expect(db.llamadas[0]).toMatchObject({
      funcion: "registrar_order",
      args: { p_pago: PAGO, p_mp_order_id: "ORD9" },
    });
    expect(conPago({ a: "https://x/y?z=1" }, "p1").a).toBe(
      "https://x/y?z=1&pago=p1",
    );
  });
});

describe("registros sin credenciales", () => {
  it("tapa la credencial de cada cuenta, los Bearer y los mails", () => {
    taparCredenciales(["APP_USR-credencial-de-prueba-1234567890"]);
    const t = limpiarTexto(
      "falló con APP_USR-credencial-de-prueba-1234567890 y Bearer abc.def para ana@correo.com",
    );
    expect(t).not.toContain("credencial-de-prueba");
    expect(t).not.toContain("abc.def");
    expect(t).not.toContain("ana@correo.com");
  });
});

describe("reintento de devoluciones", () => {
  it("reintenta las que siguen pedidas, de su cuenta, con su id como clave", async () => {
    const db = baseDeMentira(
      (l) =>
        l.funcion === "devoluciones_pendientes"
          ? { data: [{ id: DEV }], error: null }
          : { data: null, error: null },
      filas,
    );
    const d = devolver();
    expect(await reintentarDevoluciones({ db, devolver: d })).toEqual({
      revisadas: 1,
      hechas: 1,
      sinSaldo: 0,
      pendientes: 0,
      errorDeBase: null,
    });
    expect(db.llamadas[0]).toMatchObject({
      funcion: "devoluciones_pendientes",
      args: { p_cuenta: "cuenta_a" },
    });
    expect(d.pedidos[0]).toMatchObject({ claveNoDuplicar: DEV });
  });
  it("si Mercado Pago vuelve a fallar, queda pendiente para la vuelta siguiente", async () => {
    const db = baseDeMentira(
      (l) =>
        l.funcion === "devoluciones_pendientes"
          ? { data: [{ id: DEV }], error: null }
          : { data: null, error: null },
      filas,
    );
    const r = await reintentarDevoluciones({
      db,
      devolver: devolver(new Error("sin respuesta")),
    });
    expect(r).toMatchObject({ revisadas: 1, pendientes: 1 });
    expect(db.llamadas.map((l) => l.funcion)).toEqual([
      "devoluciones_pendientes",
      "anotar_falla_de_devolucion",
    ]);
  });
});
