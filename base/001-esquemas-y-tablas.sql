-- =====================================================================================
-- Paquete de cobro con Mercado Pago · base · 001 · esquemas y tablas (forma por objeto)
-- Se copia tal cual a cualquier app (no nombra ninguna). Orden: 001 → 002 → 003 → 004 → 005.
--   cobros          tablas y funciones del servidor (service_role); quien paga lee lo suyo por RLS
--   cobros_privado  funciones internas que usan las funciones de la app (nadie las ejecuta directo)
--   cobros_ganchos  funciones que el paquete llama y la app reemplaza con la misma firma
-- Lo que se paga es un "objeto" de la app (objeto_id, sin clave foránea: la suma la app si quiere).
-- Todas las tablas nacen con RLS activa y sin permisos; los da 005-permisos.sql (el último archivo).
-- Si ya existe alguno de los 3 esquemas, la creación falla y no se toca nada.
-- =====================================================================================

create schema cobros;
create schema cobros_privado;
create schema cobros_ganchos;
revoke all on schema cobros from public;
revoke all on schema cobros_privado from public;
revoke all on schema cobros_ganchos from public;

-- ---------------------------------------------------------------- cuentas que cobran
-- Cada cuenta tiene su credencial de Mercado Pago (la guarda la app, nunca la base). Las filas las carga la app.
create table cobros.cuentas (
  codigo text primary key check (codigo ~ '^[a-z][a-z0-9_]{0,39}$'),
  nombre text not null check (char_length(nombre) between 1 and 120),
  creada_en timestamptz not null default now()
);

-- ---------------------------------------------------------------- pagos
create table cobros.pagos (
  id uuid primary key default gen_random_uuid(),
  cuenta text not null references cobros.cuentas(codigo),
  objeto_id uuid,                                                        -- lo que se paga (de la app)
  pagador_id uuid references auth.users(id) on delete set null,          -- al borrar la cuenta, el pago queda sin dueño
  concepto text not null check (char_length(concepto) between 1 and 200),
  forma text not null default 'puntual' check (forma in ('puntual', 'debito')),
  -- 'NaN' pasa "monto > 0" (en Postgres NaN es mayor que todo número): se frena aparte
  monto numeric(12,2) not null constraint pagos_monto_check check (monto > 0 and monto <> 'NaN'),
  moneda text not null default 'ARS' check (moneda ~ '^[A-Z]{3}$'),
  estado text not null default 'pendiente'
    check (estado in ('pendiente', 'aprobado', 'rechazado', 'devuelto', 'contracargo', 'vencido')),
  mp_order_id text unique,
  mp_pago_id text,
  mp_suscripcion_id text,
  periodo_desde date,
  periodo_hasta date,
  aprobado_en timestamptz,
  aplicado_en timestamptz,
  para_revisar boolean not null default false,
  revisar_motivo text,
  pagina_url text check (pagina_url is null or pagina_url ~ '^https://'),
  pagina_vence_en timestamptz,
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now()
);
create index pagos_objeto on cobros.pagos (objeto_id);
create index pagos_pagador on cobros.pagos (pagador_id, creado_en desc);
create index pagos_para_revisar on cobros.pagos (creado_en) where para_revisar;
create index pagos_pendientes on cobros.pagos (pagina_vence_en) where estado = 'pendiente';
-- una cuota del débito es un pago de Mercado Pago: el mismo pago no se registra dos veces
create unique index pagos_mp_pago_debito on cobros.pagos (mp_pago_id) where forma = 'debito' and mp_pago_id is not null;
-- un solo cobro puntual pendiente por objeto y cuenta (dos "pagar" a la vez no arman dos páginas que se cobren las dos)
create unique index pagos_un_pendiente_por_objeto on cobros.pagos (cuenta, objeto_id)
  where estado = 'pendiente' and forma = 'puntual' and objeto_id is not null;

-- ---------------------------------------------------------------- historial de lo que dijo Mercado Pago
-- La clave (pago, estado) hace que el mismo estado de un pago se aplique una sola vez. Las filas sin pago son rastros
-- (débito desconocido, error del medio, error al borrar un usuario). cuenta vacía solo en el rastro del borrado.
create table cobros.historial (
  id bigint generated always as identity primary key,
  pago_id uuid references cobros.pagos(id) on delete set null,
  cuenta text references cobros.cuentas(codigo),
  estado text not null,
  origen text not null default 'aviso' check (origen in ('aviso', 'consulta', 'interno')),
  mp_order_id text,
  resultado text not null,
  detalle jsonb not null default '{}'::jsonb,
  creado_en timestamptz not null default now()
);
create unique index historial_una_vez on cobros.historial (pago_id, estado) where pago_id is not null;
create index historial_sin_pago on cobros.historial ((detalle->>'mp_pago_id')) where pago_id is null;
-- error permanente del medio: una sola vez por operación y código
create unique index historial_error_medio on cobros.historial (cuenta, mp_order_id, (detalle->>'codigo'))
  where resultado = 'error_medio';

-- ---------------------------------------------------------------- débito automático (suscripción de Mercado Pago)
create table cobros.debitos (
  id uuid primary key default gen_random_uuid(),
  cuenta text not null references cobros.cuentas(codigo),
  objeto_id uuid,
  pagador_id uuid references auth.users(id) on delete set null,
  concepto text not null check (char_length(concepto) between 1 and 200),
  moneda text not null default 'ARS' check (moneda ~ '^[A-Z]{3}$'),
  mp_suscripcion_id text not null unique,
  estado text not null default 'activo' check (estado in ('activo', 'pausado', 'cancelado')),
  monto numeric(12,2) not null check (monto > 0),
  primer_rechazo_en timestamptz,     -- primera cuota rechazada desde el último pago acreditado (lo anota el paquete)
  alta_en timestamptz not null default now(),
  baja_en timestamptz
);
create index debitos_objeto on cobros.debitos (objeto_id);
create index debitos_pagador on cobros.debitos (pagador_id);

-- ---------------------------------------------------------------- devoluciones por la API
create table cobros.devoluciones (
  id uuid primary key default gen_random_uuid(),
  cuenta text not null references cobros.cuentas(codigo),
  objeto_id uuid,
  pago_id uuid references cobros.pagos(id) on delete set null,
  pagador_id uuid references auth.users(id) on delete set null,
  monto numeric(12,2) not null check (monto >= 0),
  motivo text not null check (motivo ~ '^[a-z_]{1,40}$'),                -- los valores los elige la app
  estado text not null default 'pedida' check (estado in ('pedida', 'hecha', 'fallo_saldo', 'manual')),
  mp_devolucion_id text,
  pedida_por uuid references auth.users(id) on delete set null,
  creado_en timestamptz not null default now(),
  hecha_en timestamptz
);
create index devoluciones_objeto on cobros.devoluciones (objeto_id);
-- una devolución abierta por objeto y una por pago (también protege los pagos sin objeto)
create unique index devoluciones_una_pedida on cobros.devoluciones (objeto_id) where estado in ('pedida', 'fallo_saldo');
create unique index devoluciones_una_por_pago on cobros.devoluciones (pago_id) where estado in ('pedida', 'fallo_saldo');
create index devoluciones_pago on cobros.devoluciones (pago_id);
create index devoluciones_pagador on cobros.devoluciones (pagador_id);
create index devoluciones_pedida_por on cobros.devoluciones (pedida_por);

-- ---------------------------------------------------------------- cola de pedidos a Mercado Pago
-- Los escribe cobros_privado.pedir_mp; el servidor los lee con cobros.pedidos_pendientes, los hace con la credencial
-- de la cuenta del pedido y confirma con cobros.confirmar_pedido. De a uno por débito y en orden.
create table cobros.pedidos_mp (
  id bigint generated always as identity primary key,
  cuenta text not null references cobros.cuentas(codigo),
  tipo text not null check (tipo in ('cambiar_monto', 'pausar', 'reanudar', 'cancelar')),
  motivo text not null check (motivo ~ '^[a-z_]{1,40}$'),                -- los valores los elige la app
  debito_id uuid references cobros.debitos(id) on delete set null,
  mp_suscripcion_id text not null,
  monto numeric(12,2) check (monto is null or monto > 0),
  -- 'reemplazado': un pedido nuevo del mismo débito lo anuló antes de hacerse
  estado text not null default 'pendiente' check (estado in ('pendiente', 'hecho', 'fallido', 'reemplazado')),
  intentos integer not null default 0,
  ultimo_error text check (ultimo_error is null or char_length(ultimo_error) <= 500),
  creado_en timestamptz not null default now(),
  hecho_en timestamptz
);
create index pedidos_mp_pendientes on cobros.pedidos_mp (id) where estado = 'pendiente';
create index pedidos_mp_debito on cobros.pedidos_mp (debito_id);

-- ---------------------------------------------------------------- candados (un solo proceso a la vez)
create table cobros.candados (
  nombre text primary key check (nombre ~ '^[a-z0-9_:.-]{1,80}$'),
  ficha uuid not null,
  vence_en timestamptz not null,
  tomado_en timestamptz not null default now()
);

-- ---------------------------------------------------------------- todas las tablas nacen cerradas
do $$
declare t record;
begin
  for t in select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
           where n.nspname = 'cobros' and c.relkind = 'r' loop
    execute format('alter table cobros.%I enable row level security', t.relname);
    execute format('revoke all on cobros.%I from public, anon, authenticated', t.relname);
  end loop;
end $$;
