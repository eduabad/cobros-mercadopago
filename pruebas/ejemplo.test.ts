import { afterEach, describe, expect, it, vi } from "vitest";
import { baseDeMentira } from "./ayuda";

/**
 * La app de ejemplo (`ejemplo/`): la tarea automática solo con el secreto (comparado en tiempo constante) y la ruta de
 * avisos limita los intentos sin firma por la IP que pone Vercel (`x-real-ip`), no por la que manda quien llama.
 */
const limites: string[] = [];
vi.mock("../ejemplo/lib/base", () => ({
  baseDelServidor: () => baseDeMentira(),
}));
vi.mock("../ejemplo/lib/cobros", async (original) => {
  const real = await original<typeof import("../ejemplo/lib/cobros")>();
  return {
    ...real,
    limiteEnMemoria: async (_a: string, clave: string) => {
      limites.push(clave);
      return null;
    },
  };
});

afterEach(() => {
  delete process.env.CRON_SECRET;
});

describe("app de ejemplo", () => {
  it("la tarea automática solo pasa con el secreto exacto", async () => {
    const { esLaTarea } = await import("../ejemplo/lib/cobros");
    const pedido = (h?: string) =>
      new Request("https://x/api/tareas/diaria", {
        headers: h ? { authorization: h } : {},
      });
    expect(esLaTarea(pedido("Bearer secreto-largo"))).toBe(false); // sin CRON_SECRET, nunca
    process.env.CRON_SECRET = "secreto-largo";
    expect(esLaTarea(pedido("Bearer secreto-largo"))).toBe(true);
    expect(esLaTarea(pedido("Bearer secreto-larg"))).toBe(false);
    expect(esLaTarea(pedido())).toBe(false);
  });

  it("la ruta de avisos limita por x-real-ip, no por el primer valor de x-forwarded-for", async () => {
    process.env.MP_ACCESS_TOKEN = "TEST-credencial-de-mentira-123456";
    process.env.MP_WEBHOOK_SECRET = "clave-de-avisos-de-mentira-123456";
    const { POST } = await import("../ejemplo/app/api/avisos-mp/route");
    const r = await POST(
      new Request("https://x/api/avisos-mp?data.id=ORD1&type=order", {
        method: "POST",
        headers: {
          "x-real-ip": "10.0.0.7",
          "x-forwarded-for": "1.2.3.4, 10.0.0.7",
          "x-signature": "ts=1,v1=00",
        },
      }),
    );
    expect(r.status).toBe(401);
    expect(limites).toEqual(["ip:10.0.0.7"]);
  });
});
