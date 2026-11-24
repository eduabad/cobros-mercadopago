import { describe, expect, it } from "vitest";
import type { Debito } from "../codigo/mercado-pago/debito";
import { ErrorDelMedio } from "../codigo/motivo";
import { procesarPedidos, type PedidoMp } from "../codigo/pedidos";
import type {
  BaseDeServidor,
  RespuestaBase,
  ResultadoDebito,
} from "../codigo/tipos";

/**
 * La cola de pedidos con una base de mentira que hace lo mismo que las funciones de `base/002-funciones.sql`
 * (pedidos_pendientes, confirmar_pedido con el fallido a los 10, tomar_candado y soltar_candado) y un Mercado Pago de
 * mentira. Las mismas reglas de la base están probadas en SQL (F28 a F31 y F38 de pruebas-paquete.sql).
 */

type Fila = PedidoMp & { estado: string; intentos: number };

function colaDeMentira(pedidos: Omit<Fila, "estado" | "intentos">[]) {
  const filas: Fila[] = pedidos.map((p) => ({
    ...p,
    estado: "pendiente",
    intentos: 0,
  }));
  const candados = new Map<string, string>();
  const fallidos: number[] = [];
  const registrados: { funcion: string; args: Record<string, unknown> }[] = [];
  const debitos: Record<string, Record<string, unknown>> = {
    D1: { id: "D1", objeto_id: "O1", abono_id: null },
    D2: { id: "D2", objeto_id: null, abono_id: "A2" },
  };
  let antesDeConfirmar: ((id: number) => void) | null = null;
  const bien = (data: unknown): RespuestaBase => ({ data, error: null });
  const mal = (message: string): RespuestaBase => ({
    data: null,
    error: { message },
  });
  const db: BaseDeServidor = {
    rpc(funcion, a = {}) {
      const r = ((): RespuestaBase => {
        if (funcion === "tomar_candado") {
          if (candados.has(String(a.p_nombre))) return bien(null);
          const ficha = `ficha-${Math.random()}`;
          candados.set(String(a.p_nombre), ficha);
          return bien(ficha);
        }
        if (funcion === "soltar_candado") {
          const ok = candados.get(String(a.p_nombre)) === a.p_ficha;
          if (ok) candados.delete(String(a.p_nombre));
          return bien(ok);
        }
        if (funcion === "pedidos_pendientes") {
          const pend = filas
            .filter((q) => q.estado === "pendiente")
            .filter(
              (q) =>
                !filas.some(
                  (q2) =>
                    q2.debito_id !== null &&
                    q2.debito_id === q.debito_id &&
                    q2.estado === "pendiente" &&
                    q2.id < q.id,
                ),
            )
            .sort((x, y) => x.id - y.id)
            .slice(0, Number(a.p_limite ?? 50));
          return bien(pend.map((q) => ({ ...q })));
        }
        if (funcion === "confirmar_pedido") {
          antesDeConfirmar?.(Number(a.p_pedido));
          const q = filas.find(
            (x) => x.id === a.p_pedido && x.estado === "pendiente",
          );
          if (!q) return mal("pedido_inexistente");
          q.intentos++;
          q.estado = a.p_ok
            ? "hecho"
            : q.intentos >= 10
              ? "fallido"
              : "pendiente";
          if (q.estado === "fallido") fallidos.push(q.id);
          return bien(null);
        }
        registrados.push({ funcion, args: a });
        return bien("D");
      })();
      return Promise.resolve(r);
    },
    from(tabla) {
      return {
        select() {
          let id = "";
          const f = {
            eq(_c: string, v: string) {
              id = v;
              return f;
            },
            maybeSingle: () =>
              Promise.resolve(
                bien(tabla === "debitos" ? (debitos[id] ?? null) : null),
              ),
          };
          return f;
        },
      };
    },
  };
  return {
    db,
    filas,
    candados,
    fallidos,
    registrados,
    alConfirmar(f: (id: number) => void) {
      antesDeConfirmar = f;
    },
  };
}

function mpDeMentira(
  falla: (tipo: string, id: string) => unknown = () => null,
) {
  const hechos: string[] = [];
  const estado: Record<string, ResultadoDebito["estado"]> = {};
  const resultado = (
    id: string,
    e: ResultadoDebito["estado"],
    monto = 100,
  ): ResultadoDebito => ({
    mpSuscripcionId: id,
    referencia: null,
    estadoMedio: String(e),
    estado: e,
    monto,
    moneda: "ARS",
    paginaUrl: null,
    proximoCobro: null,
  });
  const hacer = async (
    tipo: string,
    id: string,
    e: ResultadoDebito["estado"],
    monto = 100,
  ) => {
    const f = falla(tipo, id);
    if (f) throw f;
    hechos.push(`${tipo}:${id}`);
    estado[id] = e;
    return resultado(id, e, monto);
  };
  const debito = {
    cuenta: "cuenta_a",
    pausar: (id: string) => hacer("pausar", id, "pausado"),
    reanudar: (id: string) => hacer("reanudar", id, "activo"),
    cancelar: (id: string) => hacer("cancelar", id, "cancelado"),
    cambiarMonto: (id: string, m: number) =>
      hacer("cambiar_monto", id, "activo", m),
    consultar: async (id: string) => resultado(id, estado[id] ?? "activo"),
  } as unknown as Debito;
  return { debito, hechos, estado };
}

const pedido = (
  id: number,
  tipo: PedidoMp["tipo"],
  debito_id: string | null,
  sus: string,
  monto: number | null = null,
) => ({
  id,
  cuenta: "cuenta_a",
  tipo,
  debito_id,
  mp_suscripcion_id: sus,
  monto,
});

describe("cola de pedidos a Mercado Pago", () => {
  it("hace los pedidos en orden, de a uno por débito, y anota el estado del débito", async () => {
    const c = colaDeMentira([
      pedido(1, "pausar", "D1", "S1"),
      pedido(2, "cambiar_monto", "D2", "S2", 150),
      pedido(3, "reanudar", "D1", "S1"),
    ]);
    const mp = mpDeMentira();
    const r = await procesarPedidos({ db: c.db, debitoDe: () => mp.debito });
    expect(r).toMatchObject({ ocupado: false, hechos: 3, conError: 0 });
    // el 3 (mismo débito que el 1) sale recién en la segunda lectura, después del 1
    expect(mp.hechos).toEqual(["pausar:S1", "cambiar_monto:S2", "reanudar:S1"]);
    expect(c.filas.every((f) => f.estado === "hecho")).toBe(true);
    expect(c.registrados[0]).toMatchObject({
      funcion: "registrar_debito",
      args: { p_objeto: "O1", p_estado: "pausado", p_mp_suscripcion_id: "S1" },
    });
    expect(c.registrados[1]).toMatchObject({
      funcion: "registrar_debito_de_abono",
      args: { p_abono: "A2", p_monto: 150, p_estado: "activo" },
    });
    expect(c.candados.size).toBe(0);
  });

  it("un solo proceso a la vez: el segundo no hace nada y nada se hace dos veces", async () => {
    const c = colaDeMentira([
      pedido(1, "cancelar", "D1", "S1"),
      pedido(2, "pausar", "D2", "S2"),
    ]);
    const mp = mpDeMentira();
    const [a, b] = await Promise.all([
      procesarPedidos({ db: c.db, debitoDe: () => mp.debito }),
      procesarPedidos({ db: c.db, debitoDe: () => mp.debito }),
    ]);
    expect([a.ocupado, b.ocupado].sort()).toEqual([false, true]);
    expect(mp.hechos).toEqual(["cancelar:S1", "pausar:S2"]);
    // una vuelta nueva no repite lo hecho
    await procesarPedidos({ db: c.db, debitoDe: () => mp.debito });
    expect(mp.hechos).toHaveLength(2);
  });

  it("si Mercado Pago falla, anota el error, sigue con los otros y reintenta en la vuelta siguiente", async () => {
    let fallar = true;
    const c = colaDeMentira([
      pedido(1, "pausar", "D1", "S1"),
      pedido(2, "pausar", "D2", "S2"),
    ]);
    const mp = mpDeMentira((_t, id) =>
      fallar && id === "S1" ? new ErrorDelMedio("no respondió", {}, 500) : null,
    );
    const r1 = await procesarPedidos({ db: c.db, debitoDe: () => mp.debito });
    expect(r1).toMatchObject({ hechos: 1, conError: 1 });
    expect(c.filas[0]).toMatchObject({ estado: "pendiente", intentos: 1 });
    fallar = false;
    const r2 = await procesarPedidos({ db: c.db, debitoDe: () => mp.debito });
    expect(r2).toMatchObject({ hechos: 1, conError: 0 });
    expect(c.filas[0]).toMatchObject({ estado: "hecho", intentos: 2 });
  });

  it("a los 10 intentos queda fallido y la base avisa una sola vez (pedido_fallido)", async () => {
    const c = colaDeMentira([pedido(1, "reanudar", "D1", "S1")]);
    const mp = mpDeMentira(() => new ErrorDelMedio("no", {}, 500));
    mp.estado.S1 = "pausado";
    for (let i = 0; i < 12; i++)
      await procesarPedidos({ db: c.db, debitoDe: () => mp.debito });
    expect(c.filas[0]).toMatchObject({ estado: "fallido", intentos: 10 });
    expect(c.fallidos).toEqual([1]);
  });

  it("si falla pero el débito ya quedó como se pedía, cuenta como hecho", async () => {
    const c = colaDeMentira([pedido(1, "cancelar", "D1", "S1")]);
    const mp = mpDeMentira(() => new ErrorDelMedio("ya cancelado", {}, 400));
    mp.estado.S1 = "cancelado";
    const r = await procesarPedidos({ db: c.db, debitoDe: () => mp.debito });
    expect(r).toMatchObject({ hechos: 1, conError: 0 });
    expect(c.filas[0].estado).toBe("hecho");
  });

  it("acepta pedido_inexistente: uno más nuevo lo reemplazó mientras se hacía", async () => {
    const c = colaDeMentira([pedido(1, "pausar", "D1", "S1")]);
    c.alConfirmar((id) => {
      const q = c.filas.find((f) => f.id === id);
      if (q && q.estado === "pendiente") q.estado = "reemplazado";
    });
    const mp = mpDeMentira();
    const r = await procesarPedidos({ db: c.db, debitoDe: () => mp.debito });
    expect(r).toMatchObject({ hechos: 0, reemplazados: 1, errorDeBase: null });
  });

  it("una cuenta desconocida es un error del pedido, no corta la vuelta", async () => {
    const c = colaDeMentira([
      { ...pedido(1, "pausar", "D1", "S1"), cuenta: "otra" },
      pedido(2, "pausar", "D2", "S2"),
    ]);
    const mp = mpDeMentira();
    const r = await procesarPedidos({
      db: c.db,
      debitoDe: (cuenta) => {
        if (cuenta !== "cuenta_a") throw new Error("Cuenta desconocida");
        return mp.debito;
      },
    });
    expect(r).toMatchObject({ hechos: 1, conError: 1 });
  });

  it("deja de tomar pedidos pasado el tiempo y suelta el candado", async () => {
    const c = colaDeMentira([
      pedido(1, "pausar", "D1", "S1"),
      pedido(2, "pausar", "D2", "S2"),
    ]);
    const mp = mpDeMentira();
    let t = 0;
    const r = await procesarPedidos(
      { db: c.db, debitoDe: () => mp.debito },
      { tiempoMaximoMs: 10, ahora: () => (t += 8) },
    );
    expect(r.hechos).toBe(1);
    expect(c.candados.size).toBe(0);
  });
});
