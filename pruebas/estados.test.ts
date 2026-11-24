import { describe, expect, it } from "vitest";
import {
  estadoDeDebito,
  estadoDeOrder,
  resultadoDeCuota,
  resultadoDeDebito,
  resultadoDeOrder,
} from "../codigo/mercado-pago/estados";

describe("estados de la order", () => {
  it.each([
    [{ status: "processed", status_detail: "accredited" }, "aprobado", false],
    [{ status: "processed", status_detail: "refunded" }, "devuelto", false],
    [
      { status: "processed", status_detail: "partially_refunded" },
      "aprobado",
      true,
    ],
    [
      { status: "action_required", status_detail: "waiting_retry" },
      "pendiente",
      false,
    ],
    [{ status: "created" }, "pendiente", false],
    [{ status: "failed" }, "rechazado", false],
    [{ status: "canceled" }, "vencido", false],
    [
      { status: "canceled", transactions: { payments: [{ id: "PAY1" }] } },
      "rechazado",
      false,
    ],
    [{ status: "expired" }, "vencido", false],
    [{ status: "refunded" }, "devuelto", false],
    [{ status: "charged_back" }, "contracargo", false],
    [{ status: "algo_nuevo" }, "pendiente", false],
  ])("%j → %s", (o, estado, parcial) => {
    expect(estadoDeOrder(o)).toEqual({ estado, devolucionParcial: parcial });
  });

  it("toma el monto total, la referencia, el último pago y la fecha solo si aprobó", () => {
    const r = resultadoDeOrder(
      {
        id: "ORD1",
        status: "processed",
        status_detail: "accredited",
        total_amount: "100.00",
        currency: "ARS",
        external_reference: "ref",
        last_updated_date: "2026-11-21T16:12:44.023Z",
        transactions: { payments: [{ id: "PAY1" }, { id: "PAY2" }] },
      },
      "ORD1",
    );
    expect(r).toMatchObject({
      mpOrderId: "ORD1",
      mpPagoId: "PAY2",
      referencia: "ref",
      monto: 100,
      moneda: "ARS",
      aprobadoEl: "2026-11-21T16:12:44.023Z",
    });
    expect(
      resultadoDeOrder(
        {
          id: "ORD2",
          status: "created",
          last_updated_date: "2026-11-21T16:12:44Z",
        },
        "ORD2",
      ).aprobadoEl,
    ).toBeNull();
  });
});

describe("débito automático y cuotas", () => {
  it("estado del débito", () => {
    expect(estadoDeDebito("authorized")).toBe("activo");
    expect(estadoDeDebito("paused")).toBe("pausado");
    expect(estadoDeDebito("cancelled")).toBe("cancelado");
    expect(estadoDeDebito("pending")).toBeNull();
  });
  it("la página para autorizar solo en la forma con pago pendiente y solo de Mercado Pago", () => {
    const pend = resultadoDeDebito(
      {
        id: "a1",
        status: "pending",
        init_point:
          "https://www.mercadopago.com.ar/subscriptions/checkout?preapproval_id=a1",
        auto_recurring: { transaction_amount: 100, currency_id: "ARS" },
      },
      "a1",
    );
    expect(pend.paginaUrl).toContain("mercadopago.com.ar");
    expect(
      resultadoDeDebito(
        { id: "a1", status: "pending", init_point: "https://otro.sitio/x" },
        "a1",
      ).paginaUrl,
    ).toBeNull();
    expect(
      resultadoDeDebito(
        {
          id: "a1",
          status: "authorized",
          init_point: "https://www.mercadopago.com.ar/x",
        },
        "a1",
      ).paginaUrl,
    ).toBeNull();
  });
  it("cuota cobrada, rechazada y programada", () => {
    const base = {
      id: 7034189376,
      preapproval_id: "b3f2",
      transaction_amount: 100,
      currency_id: "ARS",
      last_modified: "2026-11-21T12:12:50.000-04:00",
    };
    expect(
      resultadoDeCuota({
        ...base,
        status: "processed",
        payment: { id: 189820623589, status: "approved" },
      }),
    ).toMatchObject({
      estado: "aprobado",
      mpPagoId: "189820623589",
      mpSuscripcionId: "b3f2",
      monto: 100,
    });
    expect(
      resultadoDeCuota({
        ...base,
        status: "recycling",
        payment: { id: 1, status: "rejected" },
      }).estado,
    ).toBe("rechazado");
    expect(resultadoDeCuota({ ...base, status: "scheduled" })).toMatchObject({
      estado: null,
      mpPagoId: null,
    });
  });
});
