import { describe, expect, it } from "vitest";
import { avisarRevisiones, type Revision } from "../codigo/abonos/revisiones";
import {
  altaDeDebito,
  aplicarCambioDePrecio,
  darDeAltaAbono,
  pagarCuota,
  pedirBaja,
  sePuedeReemplazar,
} from "../codigo/abonos/servicio";
import type { Debito } from "../codigo/mercado-pago/debito";
import { anotarDebitoConsultado } from "../codigo/servicio";
import type {
  MedioDePago,
  RespuestaBase,
  ResultadoCuota,
  ResultadoDebito,
  ResultadoDelMedio,
} from "../codigo/tipos";
import { baseDeMentira, type Llamada } from "./ayuda";

const AB = "2a2b3c4d-0000-4000-8000-0000000000a1";
const YO = "2a2b3c4d-0000-4000-8000-0000000000b1";
const OTRO = "2a2b3c4d-0000-4000-8000-0000000000b2";
const PAGO = "2a2b3c4d-0000-4000-8000-0000000000c1";

const datos = {
  abono_id: AB,
  cuenta: "cuenta_a",
  pagador_id: YO,
  plan_codigo: "mensual",
  plan_nombre: "Plan mensual",
  precio: 1500,
  moneda: "ARS",
};
const bien = (data: unknown): RespuestaBase => ({ data, error: null });
const mal = (message: string): RespuestaBase => ({
  data: null,
  error: { message },
});

function responder(extra: Record<string, (l: Llamada) => RespuestaBase> = {}) {
  return (l: Llamada): RespuestaBase => {
    if (extra[l.funcion]) return extra[l.funcion](l);
    if (l.funcion === "datos_de_abono") return bien([datos]);
    if (l.funcion === "pendiente_a_reemplazar") return bien([]);
    if (l.funcion === "abrir_pago_de_abono")
      return bien([
        {
          pago_id: PAGO,
          monto: 1500,
          moneda: "ARS",
          plan_codigo: "mensual",
          plan_nombre: "Plan mensual",
          pagina_url: null,
          reusado: false,
          reemplazado_mp_order_id: null,
          horas_pagina: 24,
        },
      ]);
    if (l.funcion === "aplicar_pago") return bien({ resultado: "aplicado" });
    if (l.funcion === "tomar_candado") return bien("ficha-1");
    if (l.funcion === "nuevo_intento_de_debito") return bien(3);
    if (l.funcion === "retomar_abono") return bien(true);
    return bien(null);
  };
}

const orden = (
  estado: ResultadoDelMedio["estado"],
  estadoMedio: string,
  detalle: string | null = null,
): ResultadoDelMedio => ({
  mpOrderId: "ORD-V",
  mpPagoId: null,
  referencia: PAGO,
  estadoMedio,
  detalleMedio: detalle,
  estado,
  devolucionParcial: false,
  monto: 1500,
  moneda: "ARS",
  aprobadoEl: null,
});

function medio(consulta: ResultadoDelMedio = orden("pendiente", "created")) {
  const m = {
    cuenta: "cuenta_a",
    paginas: [] as { horas: number; referencia: string }[],
    canceladas: [] as string[],
    consultas: [] as string[],
    crearPagina: async (x: { horas: number; referencia: string }) => {
      m.paginas.push(x);
      return {
        mpOrderId: "ORD-N",
        paginaUrl: "https://www.mercadopago.com.ar/c/n",
        venceEl: "2026-12-01T00:00:00Z",
      };
    },
    consultar: async (id: string) => {
      m.consultas.push(id);
      return { ...consulta, mpOrderId: id };
    },
    cancelar: async (id: string) => {
      m.canceladas.push(id);
    },
  };
  return m as typeof m & MedioDePago;
}

const vueltas = {
  aprobado: "https://app/ok",
  rechazado: "https://app/no",
  pendiente: "https://app/p",
};

describe("abonos: alta, cobro de la cuota y baja", () => {
  it("alta del abono y sus errores conocidos", async () => {
    const db = baseDeMentira(responder({ alta_de_abono: () => bien(AB) }));
    expect(
      await darDeAltaAbono(db, {
        cuenta: "cuenta_a",
        plan: "mensual",
        pagadorId: YO,
      }),
    ).toEqual({ ok: true, abonoId: AB });
    expect(db.llamadas[0].args).toMatchObject({
      p_cuenta: "cuenta_a",
      p_plan_codigo: "mensual",
      p_pagador: YO,
      p_objeto: null,
    });
    const db2 = baseDeMentira(
      responder({ alta_de_abono: () => mal("ya_tiene_abono") }),
    );
    expect(
      await darDeAltaAbono(db2, {
        cuenta: "cuenta_a",
        plan: "mensual",
        pagadorId: YO,
      }),
    ).toEqual({ ok: false, error: "ya_tiene_abono" });
  });

  it("pagar la cuota: abre el cobro con el precio vigente y crea la página por las horas del plan", async () => {
    const db = baseDeMentira(responder());
    const m = medio();
    const r = await pagarCuota(
      { db, medio: m },
      { abonoId: AB, pagadorId: YO, titulo: (n) => `Cuota ${n}`, vueltas },
    );
    expect(r).toEqual({
      ok: true,
      paginaUrl: "https://www.mercadopago.com.ar/c/n",
      pagoId: PAGO,
      reusado: false,
    });
    expect(m.paginas[0]).toMatchObject({ horas: 24, referencia: PAGO });
    expect(db.llamadas.map((l) => l.funcion)).toEqual([
      "datos_de_abono",
      "pendiente_a_reemplazar",
      "abrir_pago_de_abono",
      "registrar_order",
    ]);
  });

  it("el abono de otra persona no se cobra", async () => {
    const db = baseDeMentira(responder());
    const r = await pagarCuota(
      { db, medio: medio() },
      { abonoId: AB, pagadorId: OTRO, titulo: (n) => n, vueltas },
    );
    expect(r).toEqual({ ok: false, error: "abono_inexistente" });
    expect(db.llamadas.map((l) => l.funcion)).toEqual(["datos_de_abono"]);
  });

  it("antes de reemplazar un pendiente con order, consulta: si ya se pagó no crea otro", async () => {
    const db = baseDeMentira(
      responder({
        pendiente_a_reemplazar: () =>
          bien([{ pago_id: PAGO, mp_order_id: "ORD-V" }]),
      }),
    );
    const m = medio(orden("aprobado", "processed"));
    const r = await pagarCuota(
      { db, medio: m },
      { abonoId: AB, pagadorId: YO, titulo: (n) => n, vueltas },
    );
    expect(r).toEqual({
      ok: false,
      error: "sin_reemplazo",
      estado: "aprobado",
    });
    expect(db.llamadas.map((l) => l.funcion)).toContain("aplicar_pago");
    expect(db.llamadas.map((l) => l.funcion)).not.toContain(
      "abrir_pago_de_abono",
    );
  });

  it("un pendiente que nadie pagó se reemplaza y se cancela su order", async () => {
    const db = baseDeMentira(
      responder({
        pendiente_a_reemplazar: () =>
          bien([{ pago_id: PAGO, mp_order_id: "ORD-V" }]),
        abrir_pago_de_abono: () =>
          bien([
            {
              pago_id: PAGO,
              monto: 1500,
              plan_nombre: "Plan mensual",
              pagina_url: null,
              reusado: false,
              reemplazado_mp_order_id: "ORD-V",
              horas_pagina: 2,
            },
          ]),
      }),
    );
    const m = medio(orden("pendiente", "action_required", "waiting_retry"));
    const r = await pagarCuota(
      { db, medio: m },
      { abonoId: AB, pagadorId: YO, titulo: (n) => n, vueltas },
    );
    expect(r.ok).toBe(true);
    expect(m.canceladas).toEqual(["ORD-V"]);
  });

  it("los errores de la base al abrir el cobro llegan con su nombre", async () => {
    const db = baseDeMentira(
      responder({ abrir_pago_de_abono: () => mal("todavia_no") }),
    );
    expect(
      await pagarCuota(
        { db, medio: medio() },
        { abonoId: AB, pagadorId: YO, titulo: (n) => n, vueltas },
      ),
    ).toEqual({
      ok: false,
      error: "todavia_no",
    });
  });

  it("se puede reemplazar solo lo terminado sin cobrar o lo pendiente sin intento", () => {
    expect(sePuedeReemplazar(orden("vencido", "expired"))).toBe(true);
    expect(sePuedeReemplazar(orden("pendiente", "created"))).toBe(true);
    expect(sePuedeReemplazar(orden("pendiente", "processing"))).toBe(false);
    expect(
      sePuedeReemplazar(orden("pendiente", "action_required", "otra")),
    ).toBe(false);
    expect(sePuedeReemplazar(orden("aprobado", "processed"))).toBe(false);
  });

  it("baja: devuelve lo que hizo la base; un abono ajeno da abono_inexistente", async () => {
    const db = baseDeMentira(
      responder({
        baja_de_abono: () =>
          bien({
            baja: true,
            motivo: null,
            pagado_hasta: "2026-12-20",
            ya: false,
            debitos: 1,
          }),
      }),
    );
    expect(await pedirBaja(db, { abonoId: AB, pagadorId: YO })).toEqual({
      ok: true,
      baja: true,
      motivo: null,
      pagadoHasta: "2026-12-20",
      ya: false,
      debitos: 1,
    });
    const db2 = baseDeMentira(
      responder({ baja_de_abono: () => mal("abono_inexistente") }),
    );
    expect(await pedirBaja(db2, { abonoId: AB, pagadorId: OTRO })).toEqual({
      ok: false,
      error: "abono_inexistente",
    });
  });
});

describe("abonos: débito automático", () => {
  const cuota: ResultadoCuota = {
    mpSuscripcionId: "SUS1",
    mpCuotaId: "1",
    mpPagoId: "PAGO1",
    estadoMedio: "processed/approved",
    detalleMedio: null,
    estado: "aprobado",
    monto: 1500,
    moneda: "ARS",
    aprobadoEl: null,
  };
  function debito(estado: ResultadoDebito["estado"] = "activo") {
    const altas: unknown[] = [];
    const d = {
      cuenta: "cuenta_a",
      altas,
      crear: async (a: unknown) => {
        altas.push(a);
        return {
          mpSuscripcionId: "SUS1",
          referencia: AB,
          estadoMedio: "authorized",
          estado,
          monto: 1500,
          moneda: "ARS",
          paginaUrl: estado ? null : "https://www.mercadopago.com.ar/sus",
          proximoCobro: null,
        };
      },
      cuotas: async () => [cuota],
    };
    return d as unknown as Debito & { altas: unknown[] };
  }

  it("con tarjeta: crea el débito por el precio del plan, lo anota y aplica la primera cuota", async () => {
    const db = baseDeMentira(responder());
    const d = debito();
    const r = await altaDeDebito(
      { db, debito: d },
      {
        abonoId: AB,
        pagadorId: YO,
        pagadorEmail: "a@b.c",
        volverA: "https://app/v",
        tokenTarjeta: "tok",
      },
    );
    expect(r).toEqual({
      ok: true,
      mpSuscripcionId: "SUS1",
      estado: "activo",
      paginaUrl: null,
      cuotasAplicadas: 1,
    });
    expect(d.altas[0]).toMatchObject({
      referencia: AB,
      monto: 1500,
      concepto: "Plan mensual",
      tokenTarjeta: "tok",
      claveNoDuplicar: `debito-${AB}-3`,
    });
    const orden = db.llamadas.map((l) => l.funcion);
    expect(orden.indexOf("retomar_abono")).toBeGreaterThan(-1);
    expect(orden.indexOf("retomar_abono")).toBeLessThan(orden.indexOf("nuevo_intento_de_debito"));
    expect(db.llamadas.find((l) => l.funcion === "retomar_abono")?.args).toEqual({ p_abono: AB, p_pagador: YO });
    expect(db.llamadas[0]).toMatchObject({ funcion: "tomar_candado", args: { p_nombre: `alta_debito:${AB}` } });
    expect(db.llamadas.at(-1)).toMatchObject({ funcion: "soltar_candado", args: { p_ficha: "ficha-1" } });
    expect(
      db.llamadas.find((l) => l.funcion === "registrar_debito_de_abono")?.args,
    ).toMatchObject({
      p_abono: AB,
      p_mp_suscripcion_id: "SUS1",
      p_estado: "activo",
    });
    expect(
      db.llamadas.find((l) => l.funcion === "aplicar_pago")?.args,
    ).toMatchObject({ p_mp_suscripcion_id: "SUS1", p_mp_pago_id: "PAGO1" });
  });

  it("sin tarjeta: devuelve la dirección para autorizar y no anota nada todavía", async () => {
    const db = baseDeMentira(responder());
    const r = await altaDeDebito(
      { db, debito: debito(null) },
      {
        abonoId: AB,
        pagadorId: YO,
        pagadorEmail: "a@b.c",
        volverA: "https://app/v",
      },
    );
    expect(r).toMatchObject({
      ok: true,
      estado: null,
      paginaUrl: "https://www.mercadopago.com.ar/sus",
      cuotasAplicadas: 0,
    });
    expect(db.llamadas.map((l) => l.funcion)).toEqual([
      "tomar_candado",
      "datos_de_abono",
      "retomar_abono",
      "nuevo_intento_de_debito",
      "soltar_candado",
    ]);
  });

  it("otra alta del mismo abono en curso: ocupado, sin pedir nada a Mercado Pago", async () => {
    const db = baseDeMentira(responder({ tomar_candado: () => bien(null) }));
    const d = debito();
    const r = await altaDeDebito(
      { db, debito: d },
      { abonoId: AB, pagadorId: YO, pagadorEmail: "a@b.c", volverA: "https://app/v" },
    );
    expect(r).toEqual({ ok: false, error: "ocupado" });
    expect(d.altas).toHaveLength(0);
  });

  it("si Mercado Pago devuelve un débito cancelado, da error y no lo anota", async () => {
    const db = baseDeMentira(responder());
    const r = await altaDeDebito(
      { db, debito: debito("cancelado") },
      { abonoId: AB, pagadorId: YO, pagadorEmail: "a@b.c", volverA: "https://app/v", tokenTarjeta: "tok" },
    );
    expect(r).toEqual({ ok: false, error: "debito_cancelado" });
    expect(db.llamadas.map((l) => l.funcion)).not.toContain("registrar_debito_de_abono");
    expect(db.llamadas.at(-1)?.funcion).toBe("soltar_candado");
  });

  it("si el abono no es de la persona al retomarlo, no crea nada", async () => {
    const db = baseDeMentira(responder({ retomar_abono: () => mal("abono_inexistente") }));
    const d = debito();
    const r = await altaDeDebito(
      { db, debito: d },
      { abonoId: AB, pagadorId: YO, pagadorEmail: "a@b.c", volverA: "https://app/v", tokenTarjeta: "tok" },
    );
    expect(r).toEqual({ ok: false, error: "abono_inexistente" });
    expect(d.altas).toHaveLength(0);
  });

  it("un abono con un débito activo no suma otro", async () => {
    const db = baseDeMentira(responder(), {
      debitos: [{ id: "D", abono_id: AB, estado: "activo" }],
    });
    const d = debito();
    const r = await altaDeDebito(
      { db, debito: d },
      {
        abonoId: AB,
        pagadorId: YO,
        pagadorEmail: "a@b.c",
        volverA: "https://app/v",
      },
    );
    expect(r).toEqual({ ok: false, error: "ya_tiene_debito" });
    expect(d.altas).toHaveLength(0);
  });

  it("el aviso de un débito lo anota por su forma: abono, objeto o el que ya estaba", async () => {
    const d: ResultadoDebito = {
      mpSuscripcionId: "SUS1",
      referencia: AB,
      estadoMedio: "authorized",
      estado: "activo",
      monto: 1500,
      moneda: "ARS",
      paginaUrl: null,
      proximoCobro: null,
    };
    const conAbono = baseDeMentira(responder(), {
      abonos: [{ id: AB, cuenta: "cuenta_a" }],
    });
    expect(await anotarDebitoConsultado(conAbono, "cuenta_a", d)).toBe(
      "debito_anotado",
    );
    expect(conAbono.llamadas[0]).toMatchObject({
      funcion: "registrar_debito_de_abono",
      args: { p_abono: AB },
    });
    const otraCuenta = baseDeMentira(responder(), {
      abonos: [{ id: AB, cuenta: "cuenta_b" }],
    });
    await anotarDebitoConsultado(otraCuenta, "cuenta_a", d);
    expect(otraCuenta.llamadas[0]).toMatchObject({
      funcion: "registrar_debito",
      args: { p_objeto: AB },
    });
    const yaEstaba = baseDeMentira(responder(), {
      debitos: [
        { id: "D", mp_suscripcion_id: "SUS1", objeto_id: null, abono_id: AB },
      ],
    });
    await anotarDebitoConsultado(yaEstaba, "cuenta_a", {
      ...d,
      estado: "pausado",
      referencia: null,
    });
    expect(yaEstaba.llamadas[0]).toMatchObject({
      funcion: "registrar_debito_de_abono",
      args: { p_estado: "pausado" },
    });
    expect(
      await anotarDebitoConsultado(baseDeMentira(), "cuenta_a", {
        ...d,
        estado: null,
      }),
    ).toBe("debito_sin_autorizar");
    expect(
      await anotarDebitoConsultado(baseDeMentira(), "cuenta_a", {
        ...d,
        referencia: "x",
      }),
    ).toBe("sin_referencia");
  });
});

describe("abonos: cambio de precio y revisiones", () => {
  it("cancela y vence los pendientes que nadie pagó, deja los pagados y pide cambiar el monto de los débitos", async () => {
    const db = baseDeMentira(
      responder({
        pendientes_con_otro_precio: () =>
          bien([
            { pago_id: "P1", mp_order_id: "ORD-1" },
            { pago_id: "P2", mp_order_id: "ORD-2" },
          ]),
        vencer_pendiente_otro_precio: () => bien(true),
        ajustar_debitos_al_precio: () => bien(2),
      }),
    );
    const m = medio();
    m.consultar = async (id: string) =>
      id === "ORD-1"
        ? orden("aprobado", "processed")
        : orden("pendiente", "created");
    const r = await aplicarCambioDePrecio(
      { db, medio: m },
      { plan: "mensual" },
    );
    expect(r).toEqual({ revisados: 2, anulados: 1, fallas: 0, debitos: 2 });
    expect(m.canceladas).toEqual(["ORD-2"]);
    expect(
      db.llamadas
        .filter((l) => l.funcion === "vencer_pendiente_otro_precio")
        .map((l) => l.args.p_pago),
    ).toEqual(["P2"]);
  });

  it("si la consulta falla, ese cobro queda como estaba", async () => {
    const db = baseDeMentira(
      responder({
        pendientes_con_otro_precio: () =>
          bien([{ pago_id: "P1", mp_order_id: "ORD-1" }]),
      }),
    );
    const m = medio();
    m.consultar = async () => {
      throw new Error("sin respuesta");
    };
    const r = await aplicarCambioDePrecio(
      { db, medio: m },
      { plan: "mensual" },
    );
    expect(r).toMatchObject({ revisados: 1, anulados: 0, fallas: 1 });
    expect(m.canceladas).toHaveLength(0);
  });

  it("revisiones: confirma las avisadas y suelta las que fallaron", async () => {
    const rev = (id: string) =>
      ({
        revision_id: id,
        pago_id: PAGO,
        cuenta: "cuenta_a",
        motivo: "reemplazado",
      }) as Revision;
    const db = baseDeMentira(
      responder({ reclamar_revisiones: () => bien([rev("R1"), rev("R2")]) }),
    );
    const r = await avisarRevisiones(db, async (x) => {
      if (x.revision_id === "R2") throw new Error("no salió el correo");
    });
    expect(r).toEqual({ avisadas: 1, soltadas: 1, errorDeBase: null });
    expect(
      db.llamadas.slice(1).map((l) => `${l.funcion}:${l.args.p_revision}`),
    ).toEqual(["confirmar_revision:R1", "soltar_revision:R2"]);
  });
});
