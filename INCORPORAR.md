# Cómo sumar el paquete de cobro a una app

Guía paso a paso para una app **Next.js (App Router) + Supabase** que quiere cobrar con Mercado Pago: pagos puntuales, débito automático, cuota por período ("abonos") y devoluciones. No hace falta conocer ninguna otra app. Lo que hace cada pieza está en `LEEME.md`; esta guía dice **qué hacer y en qué orden**.

La carpeta `ejemplo/` es una app mínima que ya hace todo esto y que se probó de punta a punta con Mercado Pago de prueba (ver "8. Probar"). Conviene tenerla abierta al lado.

## 0. Requisitos

- Next.js 15 o 16 con App Router y TypeScript estricto. Node 20 o más.
- Un proyecto de Supabase (usa `auth.users`, `auth.uid()`, `auth.role()` y los roles `anon`, `authenticated` y `service_role`). Para las tareas automáticas: las extensiones `pg_cron` y `pg_net` (Database > Extensions), o Vercel Cron.
- Una cuenta de Mercado Pago con una aplicación creada en "Tus integraciones" (credenciales de prueba y de producción).
- Dependencias (versiones con las que se probó): `npm install mercadopago@3.6.1 @supabase/supabase-js server-only` y, para el botón con sesión, `@supabase/ssr`.

## 1. Qué copiar

1. La carpeta entera `paquetes/cobros-mercadopago/` a la raíz de la app (sin cambiarle nada adentro: así se puede actualizar copiándola de nuevo).
2. En `tsconfig.json`, la ruta del código:
   ```json
   "paths": { "@cobros/*": ["./paquetes/cobros-mercadopago/codigo/*"] }
   ```
3. Si usa Vitest, sume `paquetes/**/pruebas/**/*.test.ts` a `include` y reemplace `server-only` por un archivo vacío en `resolve.alias` (las pruebas corren fuera de Next).

## 2. Instalar la base

En el editor SQL de Supabase (o como migraciones, en este orden), **una vez y en una transacción**:

1. `base/001-esquemas-y-tablas.sql`
2. `base/002-funciones.sql`
3. `base/003-ganchos.sql`
4. `base/004-abonos.sql`
5. `base/005-permisos.sql` (el cierre de permisos)
6. `base/006-abonos-servidor.sql` (funciones del servidor para la cuota por período, con sus permisos propios)
7. `base/007-revision.sql` (arreglos de la revisión de seguridad del 25/11/2026; **obligatorio**, ver `LEEME.md`, "Lo que cambió en 007")
8. `base/008-revision-diaria.sql` (la lista de débitos para la revisión diaria; ver paso 6)
9. **Su archivo propio** (paso 3).

Una base que ya tenía 001 a 005 de una versión anterior del paquete se pone al día corriendo `006`, `007` y `008`; una que ya tenía 001 a 006, corriendo `007` y `008`; una que ya tenía 001 a 007, corriendo solo `008`.

Si alguno de los esquemas `cobros`, `cobros_privado` o `cobros_ganchos` ya existe, el 001 falla sin tocar nada.

Después, en Settings > Data API > **Exposed schemas**, sume `cobros` (y el esquema de su app, si sus funciones se llaman desde el navegador o con sesión). **Nunca** exponga `cobros_privado` ni `cobros_ganchos`.

### Correr las pruebas de la base

- `base/pruebas-paquete.sql` en el editor SQL. Crea una app de prueba dentro de una transacción y la deshace sola. El resultado sale **como error, a propósito**: `RESULTADO: 209 de 209 bien | SALEN: 0 | FALLAS: ninguna`. Si su archivo propio ya reemplazó los ganchos, las pruebas G1 a G3 "salen" (no cuentan) y da `206 de 206 bien | SALEN: 3`.
- `node paquetes/cobros-mercadopago/pruebas/probar-copia-base.mjs salida.sql` controla que la base no nombre ninguna app y arma una copia con los esquemas renombrados (`zz_copia_cobros*`); corra `salida.sql` en el editor SQL: tiene que dar el mismo `RESULTADO` y no deja nada.
- Del código: `npx vitest run paquetes/cobros-mercadopago` (sin servicios de afuera) y `node paquetes/cobros-mercadopago/pruebas/probar-copia-codigo.mjs` (compila `codigo/` solo).

## 3. Su archivo propio de base

Es lo único que su app escribe sobre el paquete. Va después de `008`. Modelo completo: `ejemplo/base/mi-app.sql`. Tiene que traer:

1. **Las cuentas que cobran** (una por cada cuenta de Mercado Pago):
   ```sql
   insert into cobros.cuentas (codigo, nombre) values ('principal', 'Cuenta principal');
   ```
2. **Los 7 ganchos**, con `create or replace` y **la misma firma** que en `base/003` y `base/004` (`security definer set search_path = ''`). El más importante es `al_aprobar`: qué abre un pago aprobado.
   ```sql
   create or replace function cobros_ganchos.al_aprobar(p_pago cobros.pagos) returns jsonb
   language plpgsql security definer set search_path = '' as $$
   begin
     update mi_app.cosas set estado = 'pagada' where id = p_pago.objeto_id and estado = 'sin_pagar';
     if not found then return jsonb_build_object('revisar', 'ya_pagada'); end if;
     return '{}'::jsonb;
   end $$;
   ```
   **Obligatorios si la app usa débito automático o devoluciones:** `pedido_fallido`, `cobro_huerfano` y `devolucion_resuelta` tienen que **avisar a quien administra** (una fila en una tabla de avisos que se mire, un correo, etc.). Los que vienen en el paquete no hacen nada, y sin aviso nadie se entera de que hay que devolver un cobro o de que Mercado Pago no deja cancelar un débito. Modelo: los tres de `ejemplo/base/mi-app.sql`, que escriben en `mi_app.avisos`. Los pagos que quedan para revisar (por ejemplo, una cuota que entró después de la baja, `cobro_tras_baja`) llegan por `avisarRevisiones` (paso 6): su función `avisar` **también tiene que llegar a una persona** (no alcanza con escribir en el registro del servidor) y tirar un error si no pudo, así la revisión vuelve a salir. Modelo: la tarea de cada 5 minutos del ejemplo, que usa `mi_app.avisar`.

   Los otros (`al_cambiar`, `objeto_de_debito`, `al_cambiar_abono`) se pueden dejar como vienen si no los usa; la tabla de `LEEME.md` dice cuándo se llama cada uno.
3. **Sus funciones**, en su esquema, que llaman a las de `cobros_privado` (nadie más puede): por ejemplo "pagar" con sesión, que controla que lo que se paga sea de quien llama y abre el pago:
   ```sql
   create or replace function mi_app.pagar_cosa(p_cosa uuid) returns jsonb
   language plpgsql security definer set search_path = '' as $$
   declare c mi_app.cosas;
   begin
     select x.* into c from mi_app.cosas x where x.id = p_cosa and x.dueno = (select auth.uid());
     if c.id is null then raise exception 'cosa_inexistente'; end if;
     if c.estado <> 'sin_pagar' then raise exception 'ya_pagada'; end if;
     return cobros_privado.abrir_pago('principal', c.id, c.dueno, c.nombre, c.precio, 'ARS');
   end $$;
   ```
   Para devolver: `cobros_privado.pedir_devolucion(pago, monto, motivo, quien)`. Para la tarea diaria, **las dos**: `cobros_privado.vencer_paginas()` y `cobros_privado.reponer_cancelaciones_fallidas()` (vuelve a la cola las cancelaciones de débitos que llegaron a 10 intentos: una cancelación nunca se abandona). Modelo: `mi_app.tarea_diaria` del ejemplo.
4. **Si usa la cuota por período:** sus planes.
   ```sql
   insert into cobros.planes (cuenta, codigo, nombre, precio, rige_desde, duracion, duracion_en, gracia_dias, gracia_habiles, prueba_dias)
   values ('principal', 'mensual', 'Plan mensual', 1500, current_date, 1, 'meses', 5, false, 0);
   ```
   Un precio nuevo es **otra fila** con el mismo código y la fecha desde la que rige (nunca se cambia la vieja).
5. **El cierre:** `revoke all on all functions in schema mi_app from public, anon, authenticated, service_role;` y después un `grant execute` por cada función, solo a quien la usa. Las funciones que se creen después en los 3 esquemas del paquete nacen cerradas para todos (lo hace un disparador del paquete).

## 4. Las variables

En `.env.local` (fuera de Git) y en Vercel. **Nunca** en el código ni en el navegador, salvo las `NEXT_PUBLIC_`.

| Variable                        | Qué es                                            | Dónde se saca                                                   |
| ------------------------------- | ------------------------------------------------- | --------------------------------------------------------------- |
| `NEXT_PUBLIC_SUPABASE_URL`      | Dirección del proyecto                            | Supabase > Settings > API                                       |
| `NEXT_PUBLIC_SUPABASE_ANON_KEY` | Clave pública (para la sesión)                    | Supabase > Settings > API                                       |
| `SUPABASE_SERVICE_ROLE_KEY`     | Clave de servidor (solo el servidor)              | Supabase > Settings > API                                       |
| `MP_ACCESS_TOKEN`               | Credencial (Access Token) de la cuenta que cobra  | Mercado Pago > Tus integraciones > su aplicación > Credenciales |
| `MP_WEBHOOK_SECRET`             | Clave secreta de los avisos de esa cuenta         | Mercado Pago > su aplicación > Webhooks (paso 7)                |
| `CRON_SECRET`                   | Secreto largo al azar para las tareas automáticas | Lo inventa usted (por ejemplo `openssl rand -hex 32`)           |
| `NEXT_PUBLIC_SITIO_URL`         | Dirección pública de la app, con `https://`       | Su dominio                                                      |

Con más de una cuenta que cobra, cada una lleva su par de variables (por ejemplo `MP_ACCESS_TOKEN_TIENDA` y `MP_WEBHOOK_SECRET_TIENDA`) y su ruta de avisos.

## 5. El código del servidor

Tres archivos chicos, copiados de `ejemplo/lib/`:

- `base.ts`: el cliente de Supabase con la clave de servidor apuntando al esquema `cobros`:
  ```ts
  createClient(url, serviceRoleKey, {
    db: { schema: "cobros" },
    auth: { persistSession: false },
  }) as unknown as BaseDeServidor;
  ```
- `cobros.ts`: las cuentas con sus credenciales, leídas de **sus** variables (el paquete no lee el entorno):
  ```ts
  const cuentas = armarCuentas([
    {
      codigo: "principal",
      credencial: process.env.MP_ACCESS_TOKEN ?? "",
      claveAvisos: process.env.MP_WEBHOOK_SECRET ?? "",
    },
  ]);
  ```
  y un límite de intentos para los avisos sin firma (el ejemplo trae uno en memoria).
- `pagar.ts`: el "Pagar" (abajo).

### El botón "Pagar"

La acción del servidor llama a la función de la app **con la sesión de la persona** (así la base controla que lo que paga es suyo) y después crea la página de Mercado Pago con la credencial de la cuenta:

```ts
// ejemplo/lib/pagar.ts (resumido)
const r = await comoLaPersona.rpc("pagar_cosa", { p_cosa: cosaId }); // cliente con la sesión, esquema mi_app
const p = r.data as {
  id: string;
  monto: number;
  concepto: string;
  pagina_url: string | null;
  reemplazado_mp_order_id: string | null;
};
const pagina = await crearPaginaDePago(
  { db, medio: cuenta("principal").medio },
  {
    pago: p.id,
    monto: Number(p.monto),
    concepto: p.concepto,
    titulo: p.concepto,
    paginaUrl: p.pagina_url,
    reemplazadoMpOrderId: p.reemplazado_mp_order_id,
    horas: 2,
    vueltas: {
      aprobado: `${sitio}/pagar/vuelta`,
      rechazado: `${sitio}/pagar/vuelta`,
      pendiente: `${sitio}/pagar/vuelta`,
    },
  },
);
if (pagina.ok) redirect(pagina.paginaUrl);
```

El formulario: `ejemplo/app/pagar/BotonPagar.tsx` y `acciones.ts`. La página de vuelta recibe `?pago=<id>`; para mostrar el estado sin esperar el aviso, use `revisarPago({ db, medio }, { pagadorId: <de la sesión>, pagoId })`.

### La ruta de avisos

`app/api/avisos-mp/route.ts` (una por cuenta que cobra):

```ts
import { recibirAvisoMercadoPago } from "@cobros/mercado-pago/aviso";
export const dynamic = "force-dynamic";
export async function POST(request: Request) {
  const piezas = cuenta("principal");
  return recibirAvisoMercadoPago(request, {
    db: baseDelServidor(),
    medio: piezas.medio,
    debito: piezas.debito,
    claveAvisos: piezas.cuenta.claveAvisos,
    limite: limiteEnMemoria,
    // en Vercel, x-real-ip la pone Vercel (el primer valor de x-forwarded-for lo puede inventar quien llama)
    ip: request.headers.get("x-real-ip") ?? "desconocida",
  });
}
```

Valida la firma con la clave de la cuenta (sin firma válida: 401), consulta a Mercado Pago con la credencial de la cuenta, aplica lo consultado (nunca el cuerpo del aviso) y contesta 500 si algo falla, para que Mercado Pago reintente. Atiende pagos puntuales, el débito y sus cuotas.

### Cuota por período (si la usa)

Todo en `@cobros/abonos/servicio` (el `pagadorId` sale siempre de la sesión):

- `darDeAltaAbono(db, { cuenta, plan, pagadorId })`: el abono de la persona (uno por persona y cuenta).
- `pagarCuota({ db, medio }, { abonoId, pagadorId, titulo, vueltas })`: la página de la cuota; antes de reemplazar una página vieja le pregunta a Mercado Pago.
- `altaDeDebito({ db, debito }, { abonoId, pagadorId, pagadorEmail, volverA, tokenTarjeta })`: el débito automático por el precio vigente. `pagadorId` y `pagadorEmail` salen **de la sesión** (el mail de la cuenta de la persona), nunca de lo que manda el navegador. Con `tokenTarjeta` (del formulario de tarjeta de Mercado Pago) nace activo y cobra la primera cuota en el momento; sin token devuelve la dirección donde la persona lo autoriza. Si el abono tenía la baja pedida, el alta la saca (la persona vuelve a pagar). Dos altas a la vez del mismo abono: la segunda da `ocupado`. Si Mercado Pago devolviera un débito ya cancelado, da `debito_cancelado` y no se anota.
- Una cuota de débito no suma días y queda para revisar (para devolverla; `aplicar_pago` contesta `para_revisar`) si entra después de la baja (`cobro_tras_baja`: además se pide cancelar ese débito), si su débito está cancelado o con la cancelación pedida (`debito_cancelado`, también un débito repetido del mismo abono, que la base manda a cancelar) o si cobra menos que el precio vigente (`monto_menor_al_precio`).
- `pedirBaja(db, { abonoId, pagadorId })`: corte el día del vencimiento y pide cancelar sus débitos.
- `aplicarCambioDePrecio({ db, medio }, { plan })`: después de cargar un precio nuevo (la tarea diaria lo llama todos los días; si no cambió nada, no hace nada).
- El estado para mostrar en pantalla: la persona con sesión llama a `cobros.estado_de_mi_abono(cuenta)` (vencimiento, corte, si puede pagar).

### Devoluciones

1. Su función de la app pide la devolución (`cobros_privado.pedir_devolucion`); devuelve su id.
2. El servidor la hace: `hacerDevolucion({ db, devolver: cuenta("principal").devolver }, devolucionId)`.
3. Si contesta `{ ok: false, error: "medio" }`, la devolución queda pedida y **se reintenta sola**: la tarea de cada 5 minutos llama a `reintentarDevoluciones` (las que siguen pedidas hace más de un minuto, con el mismo id: no duplica). En la cuenta de prueba, una devolución pedida en el mismo minuto del pago falló una vez y salió bien a los 20 segundos.
4. Sin saldo en la cuenta: queda `fallo_saldo` y se llama al gancho `devolucion_resuelta` para que su app avise; se devuelve a mano y se anota con `cobros.registrar_devolucion(id, 'manual')`.

## 6. Las dos tareas automáticas

| Tarea          | Cada cuánto                    | Qué hace                                                                                                                                                                               |
| -------------- | ------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Diaria         | Una vez por día (de madrugada) | `cobros_privado.vencer_paginas()` y `cobros_privado.reponer_cancelaciones_fallidas()` (por una función suya) y, si usa abonos, `aplicarCambioDePrecio`. **Si usa débito automático:** `revisarDebitos` (`revision-de-debitos.ts`), una vez por cada cuenta que cobra (ver abajo). Ruta: `ejemplo/app/api/tareas/diaria/route.ts` |
| Cada 5 minutos | Mientras haya algo que hacer   | `procesarPedidos` (pausar, reanudar, cambiar el monto y cancelar débitos en Mercado Pago, de a uno, en orden y con un solo proceso a la vez), `avisarRevisiones` (pagos para revisar, con un aviso que llegue a una persona) y `reintentarDevoluciones` |

### La revisión diaria de los débitos (si usa débito automático)

Las cuotas de cada mes y los cambios que la persona hace desde Mercado Pago (pausar, cancelar) llegan por aviso. Si un aviso se pierde, sin esta revisión la cuota no se acredita nunca. `revisarDebitos({ db, debito: cuenta("principal").debito })` le pregunta a Mercado Pago por cada débito de esa cuenta con dueño (activos, pausados y cancelados hace menos de 40 días) y anota lo que falte **por el mismo camino que el aviso**: una cuota ya aplicada no se aplica dos veces, así que el aviso y la revisión pueden cruzarse. Primero las cuotas (solo las nuevas o con otro estado; un rechazo anterior a una cuota aprobada no se anota) y después el estado, que la base copia con la fila bloqueada y nunca sobre un débito cancelado en la base ni sobre uno con un pedido esperando en la cola. Una cuota o un débito que falla no frena a los demás y queda primero para la vuelta siguiente. La base da el orden: primero los débitos en los días de su cobro mensual (hasta 7 días después del día del mes del alta), después los revisados hace más tiempo. Corta a los 35 segundos (`maxMs`) y devuelve cuántos quedaron sin revisar (`sinRevisar`): si quedan muchos, súbale `maxMs` y el `maxDuration` de la ruta, o llámela más de una vez por día. Devuelve `errorDeBase: true` si la base no dio la lista (la ruta del ejemplo contesta 500). Conviene limitar cuántas veces por hora se puede llamar (la app que armó el paquete: 3 por hora).

La ruta de cada 5 minutos ya está hecha: `ejemplo/app/api/tareas/cada-5-minutos/route.ts`. Pide `Authorization: Bearer <CRON_SECRET>`.

### Opción A: pg_cron y pg_net (recomendada; funciona en cualquier plan de Vercel)

Guarde el secreto en Vault una vez (Supabase > SQL):

```sql
select vault.create_secret('<el mismo valor de CRON_SECRET>', 'cron_secret');
```

Y programe las dos tareas (las dos son obligatorias):

```sql
-- diaria, 06:00 UTC (03:00 en Argentina): la ruta vence páginas, repone cancelaciones y aplica los cambios de precio
select cron.schedule('cobros-diaria', '0 6 * * *', $$
  select net.http_post(
    url := 'https://<su-dominio>/api/tareas/diaria',
    headers := jsonb_build_object(
      'Authorization', 'Bearer ' || (select decrypted_secret from vault.decrypted_secrets where name = 'cron_secret'),
      'Content-Type', 'application/json'),
    body := '{}'::jsonb)
$$);

-- cada 5 minutos, solo si hay pedidos, revisiones o devoluciones esperando
select cron.schedule('cobros-cada-5-minutos', '*/5 * * * *', $$
  select net.http_post(
    url := 'https://<su-dominio>/api/tareas/cada-5-minutos',
    headers := jsonb_build_object(
      'Authorization', 'Bearer ' || (select decrypted_secret from vault.decrypted_secrets where name = 'cron_secret'),
      'Content-Type', 'application/json'),
    body := '{}'::jsonb)
  where mi_app.hay_pedidos()
     or exists (select 1 from cobros.revisiones where avisada_en is null)
     or exists (select 1 from cobros.devoluciones where estado = 'pedida')
$$);
```

La diaria va siempre por la ruta (y no con `select mi_app.tarea_diaria()` directo) porque el cambio de precio necesita hablar con Mercado Pago.

### Opción B: Vercel Cron

En `vercel.json` (y la variable `CRON_SECRET` en Vercel: Vercel la manda sola como `Authorization: Bearer …`):

```json
{
  "crons": [
    { "path": "/api/tareas/diaria", "schedule": "0 6 * * *" },
    { "path": "/api/tareas/cada-5-minutos", "schedule": "*/5 * * * *" }
  ]
}
```

Ojo: el plan gratis de Vercel solo deja tareas diarias; la de 5 minutos necesita el plan Pro (o la opción A).

## 7. El panel de Mercado Pago

En "Tus integraciones" > su aplicación:

1. **Credenciales:** copie el Access Token de prueba a `MP_ACCESS_TOKEN` (en producción, el de producción).
2. **Webhooks > Configurar notificaciones:** la dirección `https://<su-dominio>/api/avisos-mp` (en modo prueba y en modo producción), con los eventos de **Order** (pagos con Checkout Pro por order) y de **Planes y suscripciones** (débito automático y sus cuotas).
3. Guarde y copie la **clave secreta** que muestra a `MP_WEBHOOK_SECRET`.

Los nombres exactos de los menús pueden cambiar; lo que importa es que lleguen los avisos de tipo `order`, `subscription_preapproval` y `subscription_authorized_payment`. Este paso del panel no se volvió a comprobar en el encargo que armó esta guía (se usó una cuenta de prueba ya configurada).

## 8. Probar con la cuenta de prueba

1. Use las **credenciales de prueba** y los **usuarios de prueba** de Mercado Pago (vendedor y comprador; se crean en "Tus integraciones" > "Cuentas de prueba"). Las tarjetas de prueba (por ejemplo Mastercard `5031 7557 3453 0604`, vencimiento `11/30`, código `123`) aprueban si el titular se llama `APRO` y rechazan con `OTHE`.
2. Para recibir avisos reales en su computadora hace falta una dirección pública (por ejemplo un túnel). Sin ella, se puede simular: firmar el aviso como Mercado Pago (`pruebas/ayuda.ts`, `firmar`) y llamar a la ruta. La consulta a Mercado Pago que hace la ruta es real igual.
3. Qué se probó de punta a punta con la app de ejemplo (24/11/2026, Mercado Pago de prueba): la página del botón "Pagar"; un pago con tarjeta de prueba aprobado y aplicado una sola vez por la ruta de avisos (aviso firmado y simulado, consulta real); la devolución por la API (real); el débito del plan mensual con la tarjeta, con su primera cuota aplicada al abono (real, unos 12 segundos); y la baja, con la cancelación del débito hecha por la cola de pedidos (real). Detalle: `docs/entregas/PAQUETE-COBROS/punta-a-punta.json` del proyecto que armó el paquete.
4. **Lo que todavía no se comprobó con Mercado Pago:** las cuotas de los meses siguientes de un débito automático (de la segunda en adelante) y los cambios que la persona hace desde su cuenta de Mercado Pago (pausar o cancelar). El programa los atiende con los avisos `subscription_authorized_payment` y `subscription_preapproval` (paso 7) y, si un aviso se pierde, con la revisión diaria (`revisarDebitos`, paso 6), pero con Mercado Pago solo se vio la primera cuota. Para que los avisos lleguen, la aplicación de Mercado Pago de **su** app tiene que tener cargada la dirección de avisos de su app: una suscripción no acepta una dirección propia y usa la de la aplicación.
5. Antes de producción: cambie las credenciales y la clave de avisos por las de producción, cargue la dirección de producción en el panel y haga un pago real chico que después devuelva.

## 9. Lo que la app no tiene que hacer nunca

- Escribir directo en las tablas de `cobros` (solo con las funciones del paquete).
- Aplicar un pago con lo que dice el cuerpo del aviso o la dirección de vuelta (solo lo consultado a Mercado Pago, que es lo que hace el paquete).
- Usar la credencial de una cuenta para un pago de otra.
- Poner la clave de servidor, la credencial o la clave de avisos en el navegador o en Git.
