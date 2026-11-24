import "server-only";
import { crearDebito, type Debito } from "./mercado-pago/debito";
import { crearDevolucion, type Devolver } from "./mercado-pago/devolucion";
import { crearMedio } from "./mercado-pago/medio";
import type { Cuenta, MedioDePago } from "./tipos";

/**
 * Paquete de cobro · las cuentas que cobran. La app arma la lista con las credenciales que lee de SUS variables (el
 * paquete no lee el entorno) y pide las piezas de una cuenta por su código (el de `cobros.cuentas`). Cada cuenta usa
 * solo su credencial y su clave de avisos: un aviso de una cuenta nunca se consulta ni se aplica con otra (T-C9).
 */

export type PiezasDeCuenta = {
  cuenta: Cuenta;
  medio: MedioDePago;
  debito: Debito;
  devolver: Devolver;
};

const CODIGO = /^[a-z][a-z0-9_]{0,39}$/;

export function armarCuentas(
  lista: Cuenta[],
): (codigo: string) => PiezasDeCuenta {
  const piezas = new Map<string, PiezasDeCuenta>();
  for (const c of lista) {
    if (!CODIGO.test(c.codigo))
      throw new Error(`Código de cuenta inválido: ${c.codigo.slice(0, 40)}`);
    if (piezas.has(c.codigo)) throw new Error(`Cuenta repetida: ${c.codigo}`);
    if (!c.claveAvisos?.trim())
      throw new Error(`Falta la clave de avisos de la cuenta ${c.codigo}.`);
    piezas.set(c.codigo, {
      cuenta: c,
      medio: crearMedio(c),
      debito: crearDebito(c),
      devolver: crearDevolucion(c),
    });
  }
  return (codigo: string) => {
    const p = piezas.get(codigo);
    if (!p) throw new Error(`Cuenta desconocida: ${codigo.slice(0, 40)}`);
    return p;
  };
}
