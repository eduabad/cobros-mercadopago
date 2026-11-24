import { pagar } from "./acciones";

/** App de ejemplo · el botón "Pagar" de una cosa (componente del servidor; el formulario llama a la acción). */
export function BotonPagar({ cosaId }: { cosaId: string }) {
  return (
    <form action={pagar.bind(null, cosaId)}>
      <button type="submit">Pagar</button>
    </form>
  );
}
