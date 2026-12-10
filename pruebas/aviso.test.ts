import { describe, expect, it } from "vitest";
import {
  recibirAvisoMercadoPago,
  type DependenciasAviso,
} from "../codigo/mercado-pago/aviso";
import type { Debito } from "../codigo/mercado-pago/debito";
import { ErrorDelMedio } from "../codigo/motivo";
import type {
  MedioDePago,
  ResultadoCuota,
  ResultadoDelMedio,
} from "../codigo/tipos";
import { baseDeMentira, firmar, type Llamada } from "./ayuda";

const CLAVE = "clave-de-avisos-de-la-cuenta-a-1234";
const AHORA = 1_795_000_000_000;
const TS = String(AHORA / 1000);
const PAGO = "0b8f5d1e-4c3a-4f7e-9a2b-1c2d3e4f5a6b";

const order: ResultadoDelMedio = {
  mpOrderId: "ORD01ABC",
  mpPagoId: "PAY01",
  referencia: PAGO,
  estadoMedio: "processed",
  detalleMedio: "accredited",
  estado: "aprobado",
  devolucionParcial: false,
  monto: 100,
  moneda: "ARS",
  aprobadoEl: "2026-11-21T16:12:44.023Z",
};

function medio(
  cuenta: string,
  consultar: (id: string) => Promise<ResultadoDelMedio> = async () => order,
): MedioDePago & { consultas: string[] } {
  const consultas: string[] = [];
  return {
    cuenta,
    consultas,
    crearPagina: async () => ({
      mpOrderId: "x",
      paginaUrl: "https://www.mercadopago.com.ar/x",
      venceEl: "",
    }),
    consultar: async (id) => {
      consultas.push(id);
      return consultar(id);
    },
    cancelar: async () => {},
  };
}

const cuota: ResultadoCuota = {
  mpSuscripcionId: "b3f2aea381f94f6aae0e6469f05b1173",
  mpCuotaId: "7034189376",
  mpPagoId: "189820623589",
  estadoMedio: "processed/approved",
  detalleMedio: "accredited",
  estado: "aprobado",
  monto: 100,
  moneda: "ARS",
  aprobadoEl: "2026-11-21T12:12:50.000-04:00",
};

const debito = {
  cuenta: "cuenta_a",
  consultarCuota: async () => cuota,
} as unknown as Debito;

function deps(
  extra: Partial<DependenciasAviso> = {},
  responder?: (l: Llamada) => {
    data: unknown;
    error: { message: string } | null;
  },
) {
  const db = baseDeMentira(responder);
  const d: DependenciasAviso = {
    db,
    medio: medio("cuenta_a"),
    debito,
    claveAvisos: CLAVE,
    limite: async () => null,
    ip: "1.2.3.4",
    ahoraMs: AHORA,
    ...extra,
  };
  return { d, db };
}

function aviso(tipo: string, id: string, clave = CLAVE): Request {
  return new Request(
    `https://app.test/api/mp/clientes?type=${tipo}&data.id=${id}`,
    {
      method: "POST",
      headers: {
        "x-signature": firmar(id, "req-1", TS, clave),
        "x-request-id": "req-1",
      },
      body: JSON.stringify({
        data: { id },
        external_reference: "lo-que-diga-el-cuerpo-no-se-usa",
      }),
    },
  );
}

describe("aviso de Mercado Pago de una cuenta", () => {
  it("sin firma válida: 401 y no consulta ni toca la base", async () => {
    const { d, db } = deps();
    const r = await recibirAvisoMercadoPago(
      aviso("order", "ORD01ABC", "clave-de-otra-cuenta-9999"),
      d,
    );
    expect(r.status).toBe(401);
    expect(db.llamadas).toHaveLength(0);
    expect((d.medio as ReturnType<typeof medio>).consultas).toHaveLength(0);
  });

  it("con firma: consulta con su cuenta y aplica lo consultado con su cuenta, nunca el cuerpo", async () => {
    const { d, db } = deps();
    const r = await recibirAvisoMercadoPago(aviso("order", "ORD01ABC"), d);
    expect(r.status).toBe(200);
    expect(db.llamadas).toEqual([
      {
        funcion: "aplicar_pago",
        args: expect.objectContaining({
          p_cuenta: "cuenta_a",
          p_pago: PAGO,
          p_estado: "aprobado",
          p_monto: 100,
          p_mp_order_id: "ORD01ABC",
          p_origen: "aviso",
        }),
      },
    ]);
  });

  it("si la base falla: 500 para que Mercado Pago reintente", async () => {
    const { d } = deps({}, () => ({ data: null, error: { message: "caida" } }));
    expect(
      (await recibirAvisoMercadoPago(aviso("order", "ORD01ABC"), d)).status,
    ).toBe(500);
  });

  it("si Mercado Pago no conoce la order (404): registra el error una vez y contesta 200", async () => {
    const m = medio("cuenta_a", async () => {
      throw new ErrorDelMedio("no existe", {}, 404);
    });
    const { d, db } = deps({ medio: m }, (l) => ({
      data: l.funcion === "registrar_error" ? "anotado" : null,
      error: null,
    }));
    expect(
      (await recibirAvisoMercadoPago(aviso("order", "ORD01ABC"), d)).status,
    ).toBe(200);
    expect(db.llamadas[0]).toMatchObject({
      funcion: "registrar_error",
      args: { p_cuenta: "cuenta_a", p_detalle: "http_404" },
    });
  });

  it("cuota del débito: aplica con la suscripción y el pago de la cuota", async () => {
    const { d, db } = deps();
    expect(
      (
        await recibirAvisoMercadoPago(
          aviso("subscription_authorized_payment", "7034189376"),
          d,
        )
      ).status,
    ).toBe(200);
    expect(db.llamadas[0].args).toMatchObject({
      p_cuenta: "cuenta_a",
      p_pago: null,
      p_mp_suscripcion_id: cuota.mpSuscripcionId,
      p_mp_pago_id: "189820623589",
      p_estado: "aprobado",
    });
  });

  it("007: al anotar el débito por su aviso, aplica sus cuotas (la que llegó antes quedó sin aplicar)", async () => {
    const conDebito = {
      cuenta: "cuenta_a",
      consultar: async () => ({
        mpSuscripcionId: cuota.mpSuscripcionId,
        referencia: PAGO,
        estadoMedio: "authorized",
        estado: "activo",
        monto: 100,
        moneda: "ARS",
        paginaUrl: null,
        proximoCobro: null,
      }),
      cuotas: async () => [cuota],
    } as unknown as Debito;
    const { d, db } = deps({ debito: conDebito });
    expect(
      (
        await recibirAvisoMercadoPago(
          aviso("subscription_preapproval", cuota.mpSuscripcionId),
          d,
        )
      ).status,
    ).toBe(200);
    expect(db.llamadas.map((l) => l.funcion)).toEqual([
      "registrar_debito",
      "aplicar_pago",
    ]);
    expect(db.llamadas[1].args).toMatchObject({
      p_mp_suscripcion_id: cuota.mpSuscripcionId,
      p_mp_pago_id: "189820623589",
    });
  });

  it("un tipo desconocido o un id raro se ignora con 200", async () => {
    const { d, db } = deps();
    expect(
      (await recibirAvisoMercadoPago(aviso("payment", "123"), d)).status,
    ).toBe(200);
    expect(
      (await recibirAvisoMercadoPago(aviso("order", "ORD;drop"), d)).status,
    ).toBe(200);
    expect(db.llamadas).toHaveLength(0);
  });

  it("sin firma y por encima del límite: 429", async () => {
    const { d } = deps({ limite: async () => "demasiados" });
    const sinFirma = new Request(
      "https://app.test/api/mp/clientes?type=order&data.id=ORD1",
      { method: "POST" },
    );
    expect((await recibirAvisoMercadoPago(sinFirma, d)).status).toBe(429);
  });
});
