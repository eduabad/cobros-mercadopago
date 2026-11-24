-- =====================================================================================
-- App de ejemplo · su archivo propio de base. Corre DESPUÉS de base/001 a 005 del paquete, una vez, en una transacción.
-- Es lo único que una app escribe sobre el paquete: sus cuentas, sus planes, sus ganchos y sus funciones, que llaman a
-- las de cobros_privado. Todo lo de la app vive en su esquema (acá, mi_app).
-- La app de ejemplo vende "cosas" (un objeto con precio) y tiene un plan mensual (un abono).
-- =====================================================================================

create schema mi_app;
revoke all on schema mi_app from public;
grant usage on schema mi_app to authenticated, service_role;

-- ---------------------------------------------------------------- lo que vende la app
create table mi_app.cosas (
  id uuid primary key default gen_random_uuid(),
  dueno uuid not null references auth.users(id) on delete cascade,
  nombre text not null check (char_length(nombre) between 1 and 100),
  precio numeric(12,2) not null check (precio > 0),
  estado text not null default 'sin_pagar' check (estado in ('sin_pagar', 'pagada', 'devuelta')),
  creada_en timestamptz not null default now()
);
create index cosas_dueno on mi_app.cosas (dueno);
alter table mi_app.cosas enable row level security;
revoke all on mi_app.cosas from public, anon, authenticated;
grant select on mi_app.cosas to authenticated, service_role;
create policy cosas_ver_las_mias on mi_app.cosas for select to authenticated using (dueno = (select auth.uid()));

-- Avisos para quien administra (pedido fallido, devolución sin saldo, cobro huérfano).
create table mi_app.avisos (
  id bigint generated always as identity primary key,
  que text not null,
  dato jsonb not null default '{}'::jsonb,
  creado_en timestamptz not null default now()
);
alter table mi_app.avisos enable row level security;
revoke all on mi_app.avisos from public, anon, authenticated;
grant select on mi_app.avisos to service_role;

-- ---------------------------------------------------------------- la cuenta de Mercado Pago que cobra y el plan
insert into cobros.cuentas (codigo, nombre) values ('principal', 'Cuenta principal');
insert into cobros.planes (cuenta, codigo, nombre, precio, rige_desde, duracion, duracion_en, ventana_dias, gracia_dias, gracia_habiles, prueba_dias)
values ('principal', 'mensual', 'Plan mensual', 1500, current_date, 1, 'meses', 7, 5, false, 0);

-- ---------------------------------------------------------------- los ganchos (misma firma que base/003 y 004)
-- Al aprobar el pago de una cosa: la marca pagada. Si ya estaba pagada, el pago queda para revisar.
create or replace function cobros_ganchos.al_aprobar(p_pago cobros.pagos) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v text;
begin
  select c.estado into v from mi_app.cosas c where c.id = p_pago.objeto_id for update;
  if v is null then return jsonb_build_object('revisar', 'cosa_inexistente'); end if;
  if v = 'pagada' then return jsonb_build_object('revisar', 'ya_pagada'); end if;
  update mi_app.cosas set estado = 'pagada' where id = p_pago.objeto_id;
  return '{}'::jsonb;
end $$;

-- Devuelto o contracargo de una cosa: la marca devuelta.
create or replace function cobros_ganchos.al_cambiar(p_pago cobros.pagos, p_estado text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if p_estado in ('devuelto', 'contracargo') then
    update mi_app.cosas set estado = 'devuelta' where id = p_pago.objeto_id;
  end if;
end $$;

-- Las cosas no se pagan con débito automático (el débito es del plan mensual, un abono).
create or replace function cobros_ganchos.objeto_de_debito(p_cuenta text, p_objeto uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  return null;
end $$;

create or replace function cobros_ganchos.cobro_huerfano(p_cuenta text, p_estado text, p_monto numeric,
  p_aprobado_en timestamptz, p_mp_pago_id text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  insert into mi_app.avisos (que, dato) values ('devolver_cobro_huerfano', jsonb_build_object('mp_pago_id', p_mp_pago_id, 'monto', p_monto));
end $$;

-- Devolución hecha por la API: la cosa queda devuelta. Sin saldo: aviso a quien administra.
create or replace function cobros_ganchos.devolucion_resuelta(p_devolucion cobros.devoluciones, p_estado text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if p_estado in ('hecha', 'manual') and p_devolucion.objeto_id is not null then
    update mi_app.cosas set estado = 'devuelta' where id = p_devolucion.objeto_id;
  elsif p_estado = 'fallo_saldo' then
    insert into mi_app.avisos (que, dato) values ('devolucion_sin_saldo', jsonb_build_object('devolucion', p_devolucion.id));
  end if;
end $$;

create or replace function cobros_ganchos.pedido_fallido(p_pedido cobros.pedidos_mp) returns void
language plpgsql security definer set search_path = '' as $$
begin
  insert into mi_app.avisos (que, dato) values ('pedido_fallido', jsonb_build_object('pedido', p_pedido.id, 'error', p_pedido.ultimo_error));
end $$;

create or replace function cobros_ganchos.al_cambiar_abono(p_antes cobros.abonos, p_despues cobros.abonos) returns void
language plpgsql security definer set search_path = '' as $$
begin
  return;
end $$;

-- ---------------------------------------------------------------- funciones de la app
-- "Pagar" una cosa propia (con sesión): abre su pago pendiente (o reusa el que tiene) por el precio de la cosa.
create or replace function mi_app.pagar_cosa(p_cosa uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare c mi_app.cosas;
begin
  select x.* into c from mi_app.cosas x where x.id = p_cosa and x.dueno = (select auth.uid());
  if c.id is null then raise exception 'cosa_inexistente'; end if;
  if c.estado <> 'sin_pagar' then raise exception 'ya_pagada'; end if;
  return cobros_privado.abrir_pago('principal', c.id, c.dueno, c.nombre, c.precio, 'ARS');
end $$;

-- Devolver el pago de una cosa (lo llama el servidor cuando quien administra lo pide).
create or replace function mi_app.devolver_pago(p_pago uuid, p_monto numeric) returns uuid
language plpgsql security definer set search_path = '' as $$
begin
  return cobros_privado.pedir_devolucion(p_pago, p_monto, 'pedido_de_quien_administra', null);
end $$;

-- Tarea diaria (la llama el servidor desde /api/tareas/diaria): vence las páginas viejas y vuelve a poner en la cola
-- las cancelaciones de débitos que llegaron a 10 intentos (una cancelación nunca se abandona).
create or replace function mi_app.tarea_diaria() returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  return jsonb_build_object('paginas_vencidas', cobros_privado.vencer_paginas(),
                            'cancelaciones_repuestas', cobros_privado.reponer_cancelaciones_fallidas());
end $$;

-- Aviso para quien administra (lo usa el servidor para los pagos para revisar: avisarRevisiones). La app de ejemplo los
-- deja en mi_app.avisos; una app real además manda un correo o los muestra en su panel.
create or replace function mi_app.avisar(p_que text, p_dato jsonb) returns void
language sql security definer set search_path = '' as $$
  insert into mi_app.avisos (que, dato) values (left(p_que, 60), coalesce(p_dato, '{}'::jsonb))
$$;

-- ¿Hay pedidos esperando al servidor? (para la tarea de cada 5 minutos con pg_cron y pg_net)
create or replace function mi_app.hay_pedidos() returns boolean
language sql stable security definer set search_path = '' as $$
  select cobros_privado.hay_pedidos_pendientes()
$$;

-- ---------------------------------------------------------------- cierre: permisos uno por uno
revoke all on all functions in schema mi_app from public, anon, authenticated, service_role;
grant execute on function mi_app.pagar_cosa(uuid) to authenticated;
grant execute on function mi_app.devolver_pago(uuid, numeric), mi_app.tarea_diaria(), mi_app.hay_pedidos(),
  mi_app.avisar(text, jsonb) to service_role;
