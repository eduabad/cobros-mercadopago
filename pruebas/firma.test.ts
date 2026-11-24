import { describe, expect, it } from "vitest";
import { validarFirmaMercadoPago } from "../codigo/mercado-pago/firma";
import { firmar } from "./ayuda";

const SECRETO = "clave-de-prueba-de-avisos-0123456789";
const AHORA = 1_795_000_000_000;
const ts = String(AHORA / 1000);

describe("firma de los avisos (copiada tal cual del módulo de origen)", () => {
  it("acepta una firma válida, con el id en minúsculas y ts en segundos", () => {
    const r = validarFirmaMercadoPago({
      xSignature: firmar("ORD01ABC", "req-1", ts, SECRETO),
      xRequestId: "req-1",
      dataId: "ORD01ABC",
      secreto: SECRETO,
      toleranciaSeg: 1800,
      ahoraMs: AHORA,
    });
    expect(r.ok).toBe(true);
  });
  it("acepta ts en milisegundos", () => {
    const tsMs = String(AHORA);
    const r = validarFirmaMercadoPago({
      xSignature: firmar("123", "r", tsMs, SECRETO),
      xRequestId: "r",
      dataId: "123",
      secreto: SECRETO,
      toleranciaSeg: 1800,
      ahoraMs: AHORA,
    });
    expect(r.ok && r.unidadTs).toBe("ms");
  });
  it("rechaza con otra clave (la de otra cuenta)", () => {
    const r = validarFirmaMercadoPago({
      xSignature: firmar(
        "ORD01ABC",
        "req-1",
        ts,
        "otra-clave-de-otra-cuenta-999",
      ),
      xRequestId: "req-1",
      dataId: "ORD01ABC",
      secreto: SECRETO,
      ahoraMs: AHORA,
    });
    expect(r).toMatchObject({ ok: false, motivo: "FirmaInvalida" });
  });
  it("rechaza sin clave cargada, sin id y fuera de la tolerancia", () => {
    const f = firmar("1", "r", ts, SECRETO);
    expect(
      validarFirmaMercadoPago({
        xSignature: f,
        xRequestId: "r",
        dataId: "1",
        secreto: "",
        ahoraMs: AHORA,
      }),
    ).toMatchObject({ ok: false, motivo: "SinClaveSecreta" });
    expect(
      validarFirmaMercadoPago({
        xSignature: f,
        xRequestId: "r",
        dataId: "",
        secreto: SECRETO,
        ahoraMs: AHORA,
      }),
    ).toMatchObject({ ok: false, motivo: "SinDataId" });
    expect(
      validarFirmaMercadoPago({
        xSignature: f,
        xRequestId: "r",
        dataId: "1",
        secreto: SECRETO,
        toleranciaSeg: 1800,
        ahoraMs: AHORA + 3_600_000,
      }),
    ).toMatchObject({ ok: false, motivo: "TsFueraDeTolerancia" });
  });
  it("rechaza un id cambiado (firma de otra operación)", () => {
    const r = validarFirmaMercadoPago({
      xSignature: firmar("ORD01ABC", "r", ts, SECRETO),
      xRequestId: "r",
      dataId: "ORD01XYZ",
      secreto: SECRETO,
      ahoraMs: AHORA,
    });
    expect(r.ok).toBe(false);
  });
});
