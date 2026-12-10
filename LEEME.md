# Paquete de cobro con Mercado Pago

Cobra con Mercado Pago (Checkout por order, débito automático y devoluciones por la API) y guarda los pagos en la base. No sabe nada de la app que lo usa: no nombra tablas, roles, textos ni pantallas de ninguna app. La app le dice **qué** se paga (un "objeto" suyo, o un abono del paquete) y decide, en los ganchos, **qué abre** cada pago.

Estado (09/12/2026): **completo**, con los arreglos de la revisión de seguridad (`base/007`). Desde `base/008`, una revisión diaria acredita las cuotas y los cambios de un débito cuyo aviso se perdió. Falta comprobar con Mercado Pago las cuotas de los meses siguientes de un débito (ver `INCORPORAR.md`, paso 8). Trae la **base** (`base/`), el **programa** (`codigo/`: pago puntual, avisos firmados por cuenta, débito automático, devoluciones, la cola de pedidos a Mercado Pago con candado y la cuota por período), sus pruebas, una **app de ejemplo** (`ejemplo/`) probada de punta a punta con Mercado Pago de prueba y la **guía para sumarlo a otra app: `INCORPORAR.md`** (empezar por ahí).

## De dónde sale

Parte de un módulo de cobro ya usado en otro proyecto de la fábrica (Checkout Pro con la API de Orders, firma de los avisos, motivo de las fallas), adaptado a esta base, a varias cuentas que cobran y sin leer variables de entorno. `mercado-pago/firma.ts` es copia tal cual; el resto está adaptado. Lo nuevo: el débito automático, las devoluciones y las cuentas.

## El programa (`codigo/`)

| Archivo                                         | Para qué                                                                                                                                                                                                                                                                                   |
| ----------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `tipos.ts`                                      | Las piezas que pasa la app (`BaseDeServidor`, `Cuenta`, `LimiteDeIntentos`) y los resultados ya traducidos.                                                                                                                                                                                |
| `cuentas.ts`                                    | `armarCuentas([...])`: con la lista de cuentas (código de `cobros.cuentas`, credencial y clave de avisos) devuelve, por código, su medio, su débito y sus devoluciones. Cada cuenta usa solo lo suyo.                                                                                      |
| `servicio.ts`                                   | `aplicarResultado` y `aplicarCuota` (→ `cobros.aplicar_pago`), `anotarDebito` (→ `cobros.registrar_debito`), `aplicarCuotasDeDebito`, `crearPaginaDePago` (→ `cobros.registrar_order`), `revisarPago`, `registrarErrorDelMedio`, `conPago`.                                                |
| `devoluciones.ts`                               | `hacerDevolucion`: hace en Mercado Pago una devolución ya pedida y anota `hecha` o `fallo_saldo` (→ `cobros.registrar_devolucion`). La clave para no duplicar es el id de la devolución.                                                                                                   |
| `motivo.ts`                                     | Motivo de una falla para los registros, tapando credenciales, `Bearer` y mails.                                                                                                                                                                                                            |
| `mercado-pago/medio.ts`                         | La order de Checkout Pro (crear con clave para no duplicar, consultar, cancelar).                                                                                                                                                                                                          |
| `mercado-pago/debito.ts`                        | El débito automático (`/preapproval`) en sus dos formas: con la tarjeta (token) o con el enlace de Mercado Pago.                                                                                                                                                                           |
| `mercado-pago/devolucion.ts`                    | Devolución de una order o de una cuota, con clave para no duplicar.                                                                                                                                                                                                                        |
| `mercado-pago/aviso.ts`                         | `recibirAvisoMercadoPago(request, piezas)`: firma con la clave de la cuenta, consulta con su credencial y aplica con su cuenta (`order`, `subscription_preapproval`, `subscription_authorized_payment`).                                                                                   |
| `pedidos.ts`                                    | `procesarPedidos`: la cola de pedidos a Mercado Pago (pausar, reanudar, cambiar el monto, cancelar), de a uno, en orden y con un solo proceso a la vez (candado `cola`); confirma cada uno, acepta `pedido_inexistente` y anota el estado del débito. Lo llama la tarea de cada 5 minutos. |
| `abonos/servicio.ts`                            | La cuota por período: `darDeAltaAbono`, `pagarCuota` (consulta antes de reemplazar una página), `altaDeDebito` (con su primera cuota), `pedirBaja`, `aplicarCambioDePrecio` (páginas con el precio viejo y monto de los débitos).                                                          |
| `revision-de-debitos.ts`                        | `revisarDebitos`: la revisión diaria de los débitos de una cuenta (`base/008`). Le pregunta a Mercado Pago por cada débito y anota, por el mismo camino que el aviso, las cuotas y los cambios de estado que no llegaron. |
| `abonos/revisiones.ts`                          | `avisarRevisiones`: reclama los pagos para revisar, se los pasa a la app para que avise y los confirma o los suelta.                                                                                                                                                                       |
| `mercado-pago/firma.ts`, `estados.ts`, `api.ts` | Firma de los avisos, traducción de estados y pedido directo a la API.                                                                                                                                                                                                                      |

**Lo que pasa la app:** la base con clave de servidor apuntando al esquema `cobros` (Supabase: `createClient(url, service_role, { db: { schema: "cobros" } })`), la lista de cuentas con sus credenciales leídas de sus propias variables y el límite de intentos para los avisos sin firma. Una ruta de avisos por cuenta, de pocas líneas, que llama a `recibirAvisoMercadoPago`.

**Dependencias:** `mercadopago` 3.6.1, `@supabase/supabase-js`, `server-only`. Ruta sugerida en `tsconfig.json`: `@cobros/*` → `paquetes/cobros-mercadopago/codigo/*`.

**Pruebas del programa:** `pruebas/*.test.ts` (Vitest, con base y Mercado Pago de mentira) y `node paquetes/cobros-mercadopago/pruebas/probar-copia-codigo.mjs` (compila `codigo/` solo, copiado fuera de la app).

**Lo comprobado con Mercado Pago de prueba (21/11/2026):** el débito con tarjeta nace autorizado y cobra la primera cuota en el momento; con una tarjeta que rechaza, el alta misma falla (400), así que una cuota rechazada no se puede provocar en el ambiente de prueba; la forma con enlace nace pendiente y pide que la persona entre a Mercado Pago. Detalle en el informe de la fase 0 del proyecto que lo armó.

## Qué trae

| Archivo                          | Para qué                                                                                                                                                                                                                                                                                            |
| -------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `base/001-esquemas-y-tablas.sql` | Esquemas `cobros` (tablas y funciones del servidor), `cobros_privado` (funciones internas) y `cobros_ganchos` (lo que la app reemplaza). Tablas: `cuentas`, `pagos`, `historial`, `debitos`, `devoluciones`, `pedidos_mp`, `candados`. Si alguno de los 3 esquemas ya existe, falla sin tocar nada. |
| `base/002-funciones.sql`         | Aplicar lo que consultó el servidor (`cobros.aplicar_pago`), registrar la order, el débito y la devolución, la cola de pedidos a Mercado Pago, el candado, el error permanente del medio y el disparador sobre `auth.users`.                                                                        |
| `base/003-ganchos.sql`           | Los 6 ganchos por defecto (sin efecto).                                                                                                                                                                                                                                                             |
| `base/004-abonos.sql`            | La cuota por período ("abonos"): planes, abonos, revisiones y registro de cambios, con sus reglas (vencimiento, gracia hábil o corrida, prueba gratis, cortesía, baja, devoluciones que corren los días). Se copia siempre; sin planes no hace nada. Trae el gancho `al_cambiar_abono`.             |
| `base/005-permisos.sql`          | Reglas de lectura ("quien paga ve lo suyo"), permisos y el cierre. Cierra los permisos.                                                                                                                                                                                                        |
| `base/006-abonos-servidor.sql`   | Funciones del servidor para la cuota por período (alta, datos, baja, ajuste de débitos al precio), los arreglos de la revisión del 24/11 (cuotas de débito que no suman, débito repetido, número de intento del alta en la tabla `altas_de_debito`, reponer cancelaciones fallidas, devoluciones pendientes), con sus permisos al final. Una base con 001 a 005 se pone al día con este archivo solo. |
| `base/007-revision.sql`         | Arreglos de la revisión adversarial del 25/11/2026 (ver "Lo que cambió en 007"). Una base con 001 a 006 se pone al día con este archivo solo. |
| `base/008-revision-diaria.sql`   | La revisión diaria de los débitos (solo el servidor): `cobros.debitos_para_revisar` (la lista, en orden, con las cuotas que ya están), `cobros.registrar_debito_revisado` (copia el estado consultado con la fila bloqueada, nunca sobre un cancelado ni con un pedido en la cola) y `cobros.debito_revisado`; la columna `debitos.revisado_en`. Una base con 001 a 007 se pone al día con este archivo solo; se puede volver a correr. |
| `base/pruebas-paquete.sql`       | Pruebas del paquete solo, con una app de prueba dentro de la transacción. Se deshace solo; el resultado sale como error: `RESULTADO: X de Y bien`.                                                                                                                                                  |
| `pruebas/probar-copia-base.mjs`  | Controla que los SQL no nombren nada de una app y que todo viva en los 3 esquemas, y arma una copia con los esquemas renombrados (`zz_copia_cobros*`) para correr las pruebas en cualquier base.                                                                                                    |

## Qué copiar a otra app

1. La carpeta entera.
2. En la base, en orden: `base/001` a `008` (una vez, en una transacción). Después, **un archivo propio de la app** con lo que le toca (ver abajo).
3. Exponer el esquema `cobros` en la API de Supabase (Settings > API > Exposed schemas). `cobros_privado` y `cobros_ganchos`, nunca.
4. Correr `base/pruebas-paquete.sql` y `node pruebas/probar-copia-base.mjs <salida.sql>` (y correr la salida).

Necesita lo propio de Supabase: `auth.users` (quien paga), `auth.uid()` y `auth.role()` (quién llama), y los roles `anon`, `authenticated` y `service_role`. Con otra base Postgres hay que reemplazarlos.

## Lo que la app escribe (su archivo propio, después de 008)

Solo esto; nada más sobre los 3 esquemas:

- **Las cuentas que cobran:** `insert into cobros.cuentas (codigo, nombre)`. Cada cuenta tiene su credencial y su clave de avisos de Mercado Pago, que guarda la app (nunca la base).
- **Los ganchos**, con `create or replace` y **la misma firma** (una prueba lo controla):

| Gancho                                                                            | Cuándo lo llama el paquete                                                                                                                                                                    | Qué devuelve                                                                                                   |
| --------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------- |
| `al_aprobar(p_pago cobros.pagos) → jsonb`                                         | Al aprobar un pago de un objeto, con el pago bloqueado y después de los controles del paquete (una sola vez, cuenta, otra operación, monto, aprobado tardío). `p_pago` ya trae `aprobado_en`. | `{"revisar": "<motivo>"}` para dejarlo para revisar, o `{"desde", "hasta"}` con el período que abrió (o `{}`). |
| `al_cambiar(p_pago cobros.pagos, p_estado text) → void`                           | Rechazado, devuelto o contracargo de un pago de un objeto, con la fila de antes del cambio.                                                                                                   | —                                                                                                              |
| `objeto_de_debito(p_cuenta text, p_objeto uuid) → jsonb`                          | Al dar de alta un débito automático de un objeto.                                                                                                                                             | `{"pagador": uuid, "concepto": texto}` si lo acepta; vacío si no.                                              |
| `cobro_huerfano(p_cuenta, p_estado, p_monto, p_aprobado_en, p_mp_pago_id) → void` | Una vez por cobro aprobado de un débito que no existe o no tiene objeto ni abono (hay que devolverlo).                                                                                        | —                                                                                                              |
| `devolucion_resuelta(p_devolucion cobros.devoluciones, p_estado text) → void`     | Después de anotar `hecha`, `fallo_saldo` o `manual`.                                                                                                                                          | —                                                                                                              |
| `pedido_fallido(p_pedido cobros.pedidos_mp) → void`                               | Un pedido a Mercado Pago que llegó a 10 intentos.                                                                                                                                             | —                                                                                                              |
| `al_cambiar_abono(p_antes, p_despues cobros.abonos) → void`                       | Cada cambio de un abono (para cerrar lo que la app cierra cuando está cortado).                                                                                                               | —                                                                                                              |

- **Si quiere:** una clave foránea de `objeto_id` (en `pagos`, `debitos`, `devoluciones`) hacia su tabla, con `on delete set null` (conviene `deferrable initially deferred`: al borrar un usuario, el paquete y la app sueltan la fila en dos pasos de la misma transacción); y reglas de lectura propias sobre `pagos`, `debitos` y `devoluciones` (por ejemplo, que quien administra vea todo).
- **Escribe** en las tablas del paquete **solo** con sus funciones: `cobros_privado.abrir_pago`, `pedir_mp`, `pedir_devolucion`, `borrar_primer_rechazo`, `vencer_paginas`, `crear_abono`, `poner_cortesia`, `quitar_cortesia`, `pedir_baja`. **Lee** las tablas cuando quiera.

## Lo que la app tiene que programar

- Llamar `cobros_privado.vencer_paginas()` **una vez por día** (antes de sus propias tareas que miran pagos pendientes).
- Avisar a su servidor cuando `cobros_privado.hay_pedidos_pendientes()` da verdadero (por ejemplo cada 5 minutos con pg_cron y pg_net, o con Vercel Cron), para que llame a `procesarPedidos` (`pedidos.ts`): hace los pedidos de a uno, en orden y con el candado `cola`.
- Si usa revisiones (o débitos de abonos): `avisarRevisiones` (`abonos/revisiones.ts`) en la misma tarea, con un aviso que llegue a una persona.
- Si usa abonos y cambia un precio: `aplicarCambioDePrecio` (`abonos/servicio.ts`) el día que rige el precio nuevo (la tarea diaria lo puede llamar siempre).
- Si usa débito automático: `revisarDebitos` (`revision-de-debitos.ts`) **una vez por día** y por cada cuenta que cobra, para las cuotas y los cambios cuyo aviso se perdió.
- Reintentar las devoluciones que quedaron `pedida`: `reintentarDevoluciones` (`devoluciones.ts`), en la tarea de cada 5 minutos.
- Una vez por día, `cobros_privado.reponer_cancelaciones_fallidas()` (por una función suya, con `vencer_paginas`): las cancelaciones de débitos que llegaron a 10 intentos vuelven a la cola.
- Si usa débitos o devoluciones: los ganchos `pedido_fallido`, `cobro_huerfano` y `devolucion_resuelta` tienen que avisar a quien administra (los del paquete no hacen nada).

El detalle de todo esto, con el código: `INCORPORAR.md` y `ejemplo/`.

## El servidor (service_role)

Abonos, desde el servidor y con el pagador que sale de la sesión (`base/006`, 24/11/2026): `cobros.alta_de_abono` (alta con el plan vigente), `cobros.datos_de_abono` (cuenta, pagador y precio vigente, para el débito), `cobros.baja_de_abono` (solo el dueño: pide cancelar sus débitos y deja la baja si está al día) y `cobros.ajustar_debitos_al_precio` (pide cambiar el monto de los débitos de un plan al precio vigente). Las usa `abonos/servicio.ts`. Además (arreglos de la revisión): una cuota de débito de un abono no suma días y queda para revisar (`aplicar_pago` contesta `para_revisar`) si entra después de la baja (`cobro_tras_baja`, y se pide cancelar ese débito), si su débito está cancelado o con la cancelación pedida (`debito_cancelado`) o si cobra menos que el precio vigente (`monto_menor_al_precio`); un segundo débito activo del mismo abono se anota y se manda a cancelar (`debito_repetido`); `cobros.devoluciones_pendientes` lista las devoluciones para reintentar; `cobros.retomar_abono` saca la baja cuando la persona vuelve a dar de alta un débito. `006` reemplaza `aplicar_pago` de `002` con la misma firma (solo para tratar el "revisar" de la cuota de un abono).

Ejecuta todas las funciones de `cobros` y lee todas sus tablas. **Siempre** valida la firma del aviso con la clave de esa cuenta, consulta a Mercado Pago con la credencial de esa cuenta y llama a `cobros.aplicar_pago` con esa cuenta y lo **consultado** (nunca el cuerpo del aviso). Si `aplicar_pago` falla, contesta 500 para que Mercado Pago reintente. `cobros.registrar_error` deja el rastro de un error permanente (400 o 404) una vez por operación.

Cómo traducir los estados de Mercado Pago para `aplicar_pago`: una order `action_required` (también `waiting_retry`, después de un rechazo, porque la persona puede reintentar en la misma página) es `pendiente`, nunca `rechazado`. Si igual llega `rechazado` y después `aprobado` de la misma order, se aplica normal. Otras reglas de `aplicar_pago`: un segundo cobro aprobado del mismo pago con otra order queda para revisar (`otro_cobro`); un aprobado que llega después de `devuelto` o `contracargo` solo deja el rastro.

Devoluciones: `cobros_privado.pedir_devolucion` solo acepta un pago `aprobado` (`pago_no_aprobado`) y un monto mayor que 0 y no mayor que lo cobrado menos lo ya devuelto (`monto_invalido`). Un resultado `hecha` o `manual` sobre un pago que ya no está aprobado (por ejemplo, con contracargo) no cambia su estado: deja el rastro `devolucion_con_pago_<estado>`.

Un solo cobro puntual pendiente por objeto y cuenta (índice `pagos_un_pendiente_por_objeto`): si dos pedidos abren el pago a la vez, `abrir_pago` devuelve el mismo. Que un segundo cobro de un objeto ya abierto quede para revisar lo decide la app en `al_aprobar` (devolviendo `revisar`).

## Con sesión (authenticated)

Lee sus pagos, débitos, devoluciones, abonos y revisiones (por RLS) y los planes de las cuentas donde tiene abono. Ejecuta una sola función: `cobros.estado_de_mi_abono(cuenta)`, que solo devuelve el propio.

## Funciones que se agregan después

Toda función que se cree o se reemplace en `cobros`, `cobros_privado` o `cobros_ganchos` después de `005` **nace cerrada para todos** (también para el servidor), por el disparador de eventos `cobros_cierra_funciones_nuevas`: quien la agrega da sus permisos uno por uno al final de su archivo. Por eso cada tanda termina con el cierre y los permisos explícitos. El disparador solo actúa sobre esos 3 esquemas.

## Al borrar un usuario

El disparador `cobros_al_borrar_usuario` pide cancelar sus débitos antes del borrado. Nunca frena el borrado: si algo falla, deja el rastro en `cobros.historial` (`error_al_borrar_usuario`); si falla el gancho `al_cambiar_abono` al dejar el abono sin dueño, el rastro es `error_gancho_abono`. Pagos, débitos, devoluciones, abonos y cambios quedan **sin dueño**, no se borran.

## Lo que cambió en 007 (25/11/2026)

- **Cuota de un débito todavía sin anotar:** si se aprobó hace menos de 30 minutos, `aplicar_pago` falla con `debito_por_anotar` sin escribir nada; la ruta de avisos contesta 500 y Mercado Pago reintenta. Pasado ese rato, como antes (rastro y gancho `cobro_huerfano`). Al anotar un débito por su aviso, el programa aplica sus cuotas (`aviso.ts`).
- **Cambio de precio de un débito por objeto:** la cuota cobrada con el monto que tenía el débito antes del último cambio, o con el de un pedido `cambiar_monto` de ese débito (los dos, hasta 40 días), nace con lo cobrado y se aplica (antes, `monto_distinto`). `debitos` suma `monto_anterior` y `monto_cambiado_en` (los pone un disparador).
- **Otro cobro con otra order:** queda como un pago propio para revisar (`otro_cobro`, con esa order); los avisos siguientes de esa order van a ese pago. La app lo ve en su lista y lo devuelve como cualquier pago para revisar.
- **Devolución que Mercado Pago no hace (no por saldo):** `cobros.anotar_falla_de_devolucion(devolución, tope = 6)` (solo el servidor; la llama `hacerDevolucion`) suma un intento y, al tope o si el pago ya no está aprobado, la pasa a `fallo_medio` y llama a `devolucion_resuelta(devolución, fallo_medio)`. `fallo_medio` sigue abierta (como `fallo_saldo`) y se cierra con `registrar_devolucion` `hecha` o `manual`. **El gancho `devolucion_resuelta` de la app tiene que tratar `fallo_medio`.**
- **Devolución parcial sin el pago de la order:** `deOrder` falla en vez de devolver el total.

### Dónde están estos cambios

Ya están en esta copia, que es la más nueva del paquete (09/12/2026): `base/007-revision.sql`, `base/pruebas-paquete.sql` (sección 007), `pruebas/probar-copia-base.mjs` (suma 007), `codigo/mercado-pago/aviso.ts`, `codigo/devoluciones.ts`, `codigo/mercado-pago/devolucion.ts` y sus pruebas. Una app con una copia anterior la pone al día copiando la carpeta entera y corriendo `base/007` y `008` (y `006`, si no lo tenía).

## Límites conocidos

- La página vieja de un objeto se vence sin consultar a Mercado Pago; `abrir_pago` devuelve su order (`reemplazado_mp_order_id`) para que el servidor la cancele.
- Feriados: la gracia en días hábiles cuenta lunes a viernes, sin feriados.
- Débito con tarjeta: Mercado Pago cobra la primera cuota en el momento. Si el aviso de esa cuota llegara antes de que `altaDeDebito` anote el débito (en la prueba, la cuota apareció a los ~12 s), la base lo toma como cobro de un débito desconocido y llama a `cobro_huerfano`. `altaDeDebito` anota el débito apenas Mercado Pago contesta, antes de buscar las cuotas.
- El alta de un débito de un abono lleva en su clave para no duplicar un número de intento guardado en la base (`cobros.nuevo_intento_de_debito`): una nueva alta después de una baja crea otro débito. Para un débito de un objeto, la clave sigue siendo `debito-<referencia>` salvo que la app pase `claveNoDuplicar`.
- Devoluciones: en la cuenta de prueba, una devolución pedida en el mismo minuto del pago falló una vez (422) y salió bien al reintentarla con la misma clave 20 s después. La tarea de cada 5 minutos las reintenta con `reintentarDevoluciones`.
- `pagarCuota` no destraba sola una página con un intento de pago abandonado (`action_required` sin `waiting_retry`): contesta `sin_reemplazo` hasta que Mercado Pago la dé por vencida.
