-- =====================================================================================
-- Paquete de cobro con Mercado Pago · base · 005 · reglas de lectura, permisos y cierre. ES EL ÚLTIMO ARCHIVO.
-- Regla: nada para anon ni PUBLIC; quien paga (authenticated) lee sus pagos, débitos, devoluciones, abonos y revisiones
-- por RLS, y ejecuta una sola función (cobros.estado_de_mi_abono); el servidor (service_role) lee todas las tablas de
-- cobros y ejecuta sus funciones; cobros_privado y cobros_ganchos no los ejecuta nadie (solo el paquete).
-- En una base donde una función nueva nace ejecutable para todos, el cierre revoca todo en los 3 esquemas y da los
-- permisos uno por uno. Sin "alter default privileges". La app suma sus propias reglas de lectura después de esto.
-- =====================================================================================

-- ---------------------------------------------------------------- esquemas
grant usage on schema cobros to authenticated, service_role;

-- ---------------------------------------------------------------- reglas de lectura: quien paga ve lo suyo
create policy pagos_ver_lo_mio on cobros.pagos for select to authenticated using (pagador_id = (select auth.uid()));
create policy debitos_ver_lo_mio on cobros.debitos for select to authenticated using (pagador_id = (select auth.uid()));
create policy devoluciones_ver_lo_mio on cobros.devoluciones for select to authenticated using (pagador_id = (select auth.uid()));
create policy abonos_ver_lo_mio on cobros.abonos for select to authenticated using (pagador_id = (select auth.uid()));
create policy revisiones_ver_lo_mio on cobros.revisiones for select to authenticated
  using (exists (select 1 from cobros.pagos g where g.id = revisiones.pago_id and g.pagador_id = (select auth.uid())));
-- los planes los ve quien tiene un abono de esa cuenta
create policy planes_ver_con_abono on cobros.planes for select to authenticated
  using (exists (select 1 from cobros.abonos a where a.cuenta = planes.cuenta and a.pagador_id = (select auth.uid())));
-- historial, pedidos_mp, cuentas, candados y cambios: sin reglas (solo el servidor)

-- ---------------------------------------------------------------- permisos de tablas
grant select on cobros.pagos, cobros.debitos, cobros.devoluciones, cobros.abonos, cobros.revisiones, cobros.planes
  to authenticated;
grant select on all tables in schema cobros to service_role;

-- ---------------------------------------------------------------- funciones que se crean después
-- Toda función que se cree o reemplace más adelante en los 3 esquemas nace cerrada para todos (también para el
-- servidor): quien la agrega da sus permisos uno por uno. Postgres no deja cambiar el permiso por defecto de un solo
-- esquema, así que lo hace un disparador de eventos. Solo actúa sobre los 3 esquemas del paquete; en otro no hace nada.
create or replace function cobros_privado.cerrar_funciones_nuevas() returns event_trigger
language plpgsql security definer set search_path = '' as $$
declare r record;
begin
  for r in select c.object_identity from pg_event_trigger_ddl_commands() c
           where c.object_type in ('function', 'procedure') and c.schema_name in ('cobros', 'cobros_privado', 'cobros_ganchos') loop
    execute format('revoke all on routine %s from public, anon, authenticated, service_role', r.object_identity);
  end loop;
end $$;

-- ---------------------------------------------------------------- cierre de funciones y permisos uno por uno
revoke all on all functions in schema cobros from public, anon, authenticated, service_role;
revoke all on all functions in schema cobros_privado from public, anon, authenticated, service_role;
revoke all on all functions in schema cobros_ganchos from public, anon, authenticated, service_role;

grant execute on function
  cobros.aplicar_pago(text, uuid, text, numeric, text, text, text, timestamptz, text, text),
  cobros.registrar_order(uuid, text, text, timestamptz),
  cobros.registrar_debito(text, uuid, text, numeric, text),
  cobros.registrar_devolucion(uuid, text, text),
  cobros.pedidos_pendientes(integer),
  cobros.confirmar_pedido(bigint, boolean, text),
  cobros.registrar_error(text, text, text, text),
  cobros.tomar_candado(text, integer),
  cobros.soltar_candado(text, uuid),
  -- cuota por período (004)
  cobros.calcular_corte(date, boolean, date, date, boolean, boolean, integer, boolean),
  cobros.calcular_prueba(date, integer),
  cobros.abrir_pago_de_abono(uuid),
  cobros.pendiente_a_reemplazar(uuid),
  cobros.pendientes_con_otro_precio(text, text),
  cobros.vencer_pendiente_otro_precio(uuid),
  cobros.reclamar_revisiones(integer),
  cobros.confirmar_revision(uuid),
  cobros.soltar_revision(uuid),
  cobros.completar_base_cortesia(),
  cobros.registrar_debito_de_abono(text, uuid, text, numeric, text),
  cobros.estado_de_mi_abono(text, uuid)
to service_role;

-- única función del paquete para usuarios con sesión: con sesión, solo devuelve el abono propio
grant execute on function cobros.estado_de_mi_abono(text, uuid) to authenticated;

-- desde acá, lo que se cree en los 3 esquemas nace cerrado (ver arriba)
drop event trigger if exists cobros_cierra_funciones_nuevas;
create event trigger cobros_cierra_funciones_nuevas on ddl_command_end when tag in ('CREATE FUNCTION', 'CREATE PROCEDURE')
  execute function cobros_privado.cerrar_funciones_nuevas();
