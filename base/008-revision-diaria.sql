-- =====================================================================================
-- Paquete de cobro con Mercado Pago · 008: la revisión diaria de los débitos (09/12/2026)
-- Va después de 007. Una base con 001 a 007 se pone al día con este archivo solo. Se puede volver a correr.
--
-- Para qué: las cuotas de un débito automático y los cambios que la persona hace desde Mercado Pago (pausar, cancelar)
-- llegan por aviso. Si un aviso se pierde, la tarea diaria del servidor (`revisarDebitos`, codigo/revision-de-debitos.ts)
-- le pregunta a Mercado Pago por cada débito de esta lista y anota lo que falte por el MISMO camino que el aviso
-- (`aplicar_pago`, que no aplica dos veces lo mismo, y `registrar_debito` / `registrar_debito_de_abono`).
--
-- 1. `debitos_para_revisar`: los débitos activos o pausados de la cuenta, y los cancelados hace menos de
--    p_dias_cancelado días (por una cuota cobrada justo antes de la baja); solo los que tienen dueño (objeto o abono).
--    Primero los que están en los días de su cobro mensual (hasta 7 días después del día del mes del alta, cuando
--    Mercado Pago cobra y reintenta); después, los revisados hace más tiempo. `con_pedido`: tiene un pedido a Mercado
--    Pago esperando en la cola. `cuotas_conocidas`: {mp_pago_id: estado} de las cuotas que ya están en `pagos`, para no
--    volver a mandarlas a la base.
-- 2. `registrar_debito_revisado`: copia el estado y el monto que consultó el servidor, con la fila bloqueada, salvo que
--    el débito esté cancelado en la base (la baja es nuestra) o tenga un pedido esperando en la cola (la cola está por
--    cambiarlo). Así el control y la escritura pasan en el mismo momento.
-- 3. `debito_revisado`: anota cuándo se revisó un débito (para el orden de la lista).
-- Solo el servidor (service_role).
-- =====================================================================================

alter table cobros.debitos add column if not exists revisado_en timestamptz;
create index if not exists pagos_suscripcion on cobros.pagos (mp_suscripcion_id) where mp_suscripcion_id is not null;

drop function if exists cobros.debitos_para_revisar(text, integer);
create function cobros.debitos_para_revisar(p_cuenta text, p_dias_cancelado integer default 40)
returns table (mp_suscripcion_id text, estado text, monto numeric, con_pedido boolean, cuotas_conocidas jsonb)
language sql stable security definer set search_path = '' as $$
  select d.mp_suscripcion_id, d.estado, d.monto,
         exists (select 1 from cobros.pedidos_mp p
                 where p.mp_suscripcion_id = d.mp_suscripcion_id and p.cuenta = d.cuenta and p.estado = 'pendiente'),
         coalesce((select jsonb_object_agg(g.mp_pago_id, g.estado) from cobros.pagos g
                   where g.mp_suscripcion_id = d.mp_suscripcion_id and g.cuenta = d.cuenta and g.mp_pago_id is not null),
                  '{}'::jsonb)
  from cobros.debitos d
  where d.cuenta = p_cuenta
    and (d.objeto_id is not null or d.abono_id is not null)
    and (d.estado in ('activo', 'pausado')
         or (d.estado = 'cancelado'
             and d.baja_en > now() - make_interval(days => least(greatest(coalesce(p_dias_cancelado, 40), 0), 400))))
  order by
    mod(extract(day from now() at time zone 'America/Argentina/Buenos_Aires')::int
        - extract(day from d.alta_en at time zone 'America/Argentina/Buenos_Aires')::int + 31, 31) <= 7 desc,
    d.revisado_en nulls first, d.alta_en, d.id
$$;

create or replace function cobros.registrar_debito_revisado(p_cuenta text, p_mp_suscripcion_id text, p_monto numeric,
  p_estado text)
returns text language plpgsql security definer set search_path = '' as $$
declare d cobros.debitos;
begin
  if p_estado is null or p_estado not in ('activo', 'pausado', 'cancelado') or p_monto is null or p_monto <= 0 then
    raise exception 'dato_invalido';
  end if;
  select x.* into d from cobros.debitos x
  where x.mp_suscripcion_id = p_mp_suscripcion_id and x.cuenta = p_cuenta for update;
  if d.id is null then return 'sin_debito'; end if;
  if d.estado = 'cancelado'
     or exists (select 1 from cobros.pedidos_mp p
                where p.mp_suscripcion_id = d.mp_suscripcion_id and p.cuenta = d.cuenta and p.estado = 'pendiente') then
    return 'salteado';
  end if;
  if d.estado = p_estado and d.monto = p_monto then return 'igual'; end if;
  if d.abono_id is not null then
    perform cobros.registrar_debito_de_abono(p_cuenta, d.abono_id, p_mp_suscripcion_id, p_monto, p_estado);
  elsif d.objeto_id is not null then
    perform cobros.registrar_debito(p_cuenta, d.objeto_id, p_mp_suscripcion_id, p_monto, p_estado);
  else
    return 'sin_dueno';
  end if;
  return 'anotado';
end $$;

create or replace function cobros.debito_revisado(p_cuenta text, p_mp_suscripcion_id text) returns void
language sql security definer set search_path = '' as $$
  update cobros.debitos set revisado_en = now() where mp_suscripcion_id = p_mp_suscripcion_id and cuenta = p_cuenta
$$;

-- ---------------------------------------------------------------- permisos (nacen cerradas por el disparador de 005)
revoke all on function cobros.debitos_para_revisar(text, integer),
  cobros.registrar_debito_revisado(text, text, numeric, text),
  cobros.debito_revisado(text, text)
  from public, anon, authenticated, service_role;
grant execute on function cobros.debitos_para_revisar(text, integer),
  cobros.registrar_debito_revisado(text, text, numeric, text),
  cobros.debito_revisado(text, text)
  to service_role;
