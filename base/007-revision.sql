-- =====================================================================================
-- Paquete de cobro con Mercado Pago · base · 007 · arreglos de la revisión adversarial (25/11/2026)
-- Va DESPUÉS de 006. Las funciones nuevas nacen cerradas (disparador cobros_cierra_funciones_nuevas de 005) y este
-- archivo da sus permisos uno por uno al final. Una base que ya tiene 001 a 006 se pone al día corriendo solo este archivo.
-- No nombra ninguna app. Qué cambia (detalle en LEEME.md, "Lo que cambió en 007"):
--  1. Cuota aprobada de un débito que todavía no está anotado (hace menos de 30 minutos): aplicar_pago falla con
--     'debito_por_anotar' sin escribir nada (el servidor contesta 500 y Mercado Pago reintenta). Antes se daba por
--     huérfana enseguida (gancho cobro_huerfano: "devolvelo") y la cuota de un débito por enlace no se aplicaba nunca.
--  2. Cuota de un débito por objeto cobrada con el monto de antes o de después de un cambio de precio: nace con lo cobrado
--     y se aplica (antes quedaba 'monto_distinto' y la persona perdía el acceso). debitos suma monto_anterior y
--     monto_cambiado_en, que pone un disparador al cambiar el monto.
--  3. Otro cobro aprobado del mismo pago con una order que no es de ningún pago: queda como un pago propio para revisar
--     ('otro_cobro', con esa order), así la app lo ve y lo devuelve. Antes la revisión quedaba sobre el pago bueno (que no
--     estaba para revisar) y devolver devolvía el pago bueno.
--  4. Devolución que Mercado Pago no hace por otra causa que el saldo: cobros.anotar_falla_de_devolucion suma un intento y,
--     al tope (6, unos 30 minutos de reintentos) o si el pago ya no está aprobado, la pasa a 'fallo_medio' (abierta y
--     visible, como 'fallo_saldo') y llama al gancho devolucion_resuelta con ese estado. Se cierra con
--     registrar_devolucion 'hecha' o 'manual'. Antes quedaba 'pedida' para siempre.
-- =====================================================================================

-- ---------------------------------------------------------------- 1. débitos: el monto de antes del último cambio
alter table cobros.debitos add column if not exists monto_anterior numeric(12,2),
  add column if not exists monto_cambiado_en timestamptz;

create or replace function cobros_privado.anotar_cambio_de_monto() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.monto is distinct from old.monto then
    new.monto_anterior := old.monto;
    new.monto_cambiado_en := now();
  end if;
  return new;
end $$;
drop trigger if exists debitos_cambio_de_monto on cobros.debitos;
create trigger debitos_cambio_de_monto before update of monto on cobros.debitos
  for each row execute function cobros_privado.anotar_cambio_de_monto();

-- ---------------------------------------------------------------- 2. devoluciones: intentos y 'fallo_medio'
alter table cobros.devoluciones add column if not exists intentos integer not null default 0;
alter table cobros.devoluciones drop constraint if exists devoluciones_estado_check;
alter table cobros.devoluciones add constraint devoluciones_estado_check
  check (estado in ('pedida', 'hecha', 'fallo_saldo', 'fallo_medio', 'manual'));
-- una devolución abierta (pedida o que falló) por objeto y una por pago
drop index if exists cobros.devoluciones_una_pedida;
drop index if exists cobros.devoluciones_una_por_pago;
create unique index devoluciones_una_pedida on cobros.devoluciones (objeto_id) where estado in ('pedida', 'fallo_saldo', 'fallo_medio');
create unique index devoluciones_una_por_pago on cobros.devoluciones (pago_id) where estado in ('pedida', 'fallo_saldo', 'fallo_medio');

-- Solo el servidor: Mercado Pago no hizo una devolución pedida (error que no es de saldo). Suma un intento; al tope
-- (p_tope, 6 por defecto) o si el pago ya no está aprobado (se devolvió desde el panel de Mercado Pago, tuvo un
-- contracargo), la pasa a 'fallo_medio' y llama al gancho devolucion_resuelta con ese estado. Devuelve el estado.
-- Errores: devolucion_inexistente (no existe o no está pedida).
create or replace function cobros.anotar_falla_de_devolucion(p_devolucion uuid, p_tope integer default 6) returns text
language plpgsql security definer set search_path = '' as $$
declare v cobros.devoluciones; v_pago text;
begin
  select x.* into v from cobros.devoluciones x where x.id = p_devolucion for update;
  if v.id is null or v.estado <> 'pedida' then raise exception 'devolucion_inexistente'; end if;
  select g.estado into v_pago from cobros.pagos g where g.id = v.pago_id;
  update cobros.devoluciones
     set intentos = intentos + 1,
         estado = case when intentos + 1 >= greatest(coalesce(p_tope, 6), 1) or v_pago is distinct from 'aprobado'
                       then 'fallo_medio' else estado end
   where id = v.id
  returning * into v;
  if v.estado = 'fallo_medio' then perform cobros_ganchos.devolucion_resuelta(v, 'fallo_medio'); end if;
  return v.estado;
end $$;

-- ---------------------------------------------------------------- 3. aplicar_pago (misma firma que 006)
create or replace function cobros.aplicar_pago(
  p_cuenta text, p_pago uuid, p_estado text, p_monto numeric, p_moneda text,
  p_mp_order_id text default null, p_mp_pago_id text default null, p_aprobado_en timestamptz default null,
  p_mp_suscripcion_id text default null, p_origen text default 'aviso')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  g cobros.pagos; d cobros.debitos; v_ins integer; v_res text := 'aplicado'; v_motivo text; v_r jsonb; v_order_antes text;
  g2 cobros.pagos; v_otro uuid; v_monto numeric;
begin
  if not exists (select 1 from cobros.cuentas k where k.codigo = p_cuenta) then raise exception 'cuenta_invalida'; end if;
  if p_estado is null or p_estado not in ('pendiente', 'aprobado', 'rechazado', 'devuelto', 'contracargo', 'vencido') then
    raise exception 'estado_invalido';
  end if;

  if p_pago is null and p_mp_suscripcion_id is not null then          -- cuota del débito automático
    select x.* into d from cobros.debitos x where x.mp_suscripcion_id = p_mp_suscripcion_id;
    if d.id is not null and d.cuenta <> p_cuenta then                 -- otra cuenta: no se escribe nada en ella
      insert into cobros.historial (pago_id, cuenta, estado, origen, mp_order_id, resultado)
      values (null, p_cuenta, p_estado, p_origen, p_mp_order_id, 'cuenta_distinta');
      return jsonb_build_object('resultado', 'rechazado', 'motivo', 'cuenta_distinta');
    end if;
    -- 007 (1): una cuota aprobada hace menos de 30 minutos de un débito que todavía no está anotado no deja nada: el
    -- servidor contesta 500, Mercado Pago reintenta y el débito suele quedar anotado enseguida (al anotarlo, el programa
    -- aplica sus cuotas). Pasado ese rato, es un cobro huérfano (como antes).
    if d.id is null and p_estado = 'aprobado' and p_aprobado_en is not null and p_aprobado_en > now() - interval '30 minutes' then
      raise exception 'debito_por_anotar';
    end if;
    if d.id is null then                                              -- queda rastro
      perform cobros_privado.cobro_huerfano(p_cuenta, p_estado, p_monto, p_aprobado_en, p_mp_pago_id);
      insert into cobros.historial (pago_id, cuenta, estado, origen, mp_order_id, resultado, detalle)
      values (null, p_cuenta, p_estado, p_origen, p_mp_order_id, 'debito_inexistente',
              jsonb_build_object('mp_suscripcion_id', p_mp_suscripcion_id, 'mp_pago_id', p_mp_pago_id));
      return jsonb_build_object('resultado', 'debito_inexistente');
    end if;
    select x.* into g from cobros.pagos x where x.mp_pago_id = p_mp_pago_id and x.forma = 'debito';
    if g.id is null then
      if p_mp_pago_id is null then raise exception 'falta_mp_pago_id'; end if;
      -- débito sin objeto ni abono (el objeto se borró): rastro con los ids y baja del débito. Un débito de abono nunca es huérfano.
      if d.objeto_id is null and d.abono_id is null then
        perform cobros_privado.cobro_huerfano(p_cuenta, p_estado, p_monto, p_aprobado_en, p_mp_pago_id);
        insert into cobros.historial (pago_id, cuenta, estado, origen, mp_order_id, resultado, detalle)
        values (null, p_cuenta, p_estado, p_origen, p_mp_order_id, 'debito_sin_objeto',
                jsonb_build_object('mp_suscripcion_id', p_mp_suscripcion_id, 'mp_pago_id', p_mp_pago_id, 'debito', d.id));
        perform cobros_privado.pedir_mp('cancelar', 'sin_objeto', array[d.id]);
        return jsonb_build_object('resultado', 'debito_sin_objeto');
      end if;
      -- 007 (2): la cuota de un débito por objeto con el monto de antes o de después de un cambio de precio (el que tenía
      -- el débito antes del último cambio, o el de un pedido de cambio de monto, de hasta 40 días) nace con lo cobrado:
      -- no queda 'monto_distinto'. Otro monto, como antes: nace con el del débito y queda para revisar.
      v_monto := case when d.objeto_id is not null and p_monto is not null and p_monto > 0
                       and (p_monto = d.monto
                            or (p_monto = d.monto_anterior and d.monto_cambiado_en > now() - interval '40 days')
                            or exists (select 1 from cobros.pedidos_mp q where q.debito_id = d.id and q.tipo = 'cambiar_monto'
                                       and q.monto = p_monto and q.creado_en > now() - interval '40 days'))
                      then p_monto else d.monto end;
      insert into cobros.pagos (cuenta, objeto_id, abono_id, plan_codigo, pagador_id, concepto, forma, monto, moneda,
                                mp_pago_id, mp_suscripcion_id)
      select d.cuenta, d.objeto_id, d.abono_id, ab.plan_codigo, d.pagador_id, d.concepto, 'debito', v_monto, d.moneda,
             p_mp_pago_id, p_mp_suscripcion_id
      from (select 1) uno left join cobros.abonos ab on ab.id = d.abono_id
      returning * into g;
    end if;
    p_pago := g.id;
  end if;

  -- 007 (3): los avisos de la order de un "otro cobro" (pago propio para revisar) van a ese pago, no al original
  if p_pago is not null and p_mp_order_id is not null then
    select x.id into v_otro from cobros.pagos x
    where x.mp_order_id = p_mp_order_id and x.id <> p_pago and x.cuenta = p_cuenta and x.revisar_motivo = 'otro_cobro';
    if v_otro is not null then p_pago := v_otro; end if;
  end if;

  select x.* into g from cobros.pagos x where x.id = p_pago for update;
  if g.id is null then
    insert into cobros.historial (pago_id, cuenta, estado, origen, mp_order_id, resultado, detalle)
    values (null, p_cuenta, p_estado, p_origen, p_mp_order_id, 'pago_inexistente',
            jsonb_strip_nulls(jsonb_build_object('pago', p_pago, 'mp_suscripcion_id', p_mp_suscripcion_id, 'mp_pago_id', p_mp_pago_id)));
    return jsonb_build_object('resultado', 'pago_inexistente');
  end if;
  -- un aviso de una cuenta nunca aplica un pago de otra
  if g.cuenta <> p_cuenta then
    insert into cobros.historial (pago_id, cuenta, estado, origen, mp_order_id, resultado)
    values (null, p_cuenta, p_estado, p_origen, p_mp_order_id, 'cuenta_distinta');
    return jsonb_build_object('resultado', 'rechazado', 'motivo', 'cuenta_distinta');
  end if;
  -- el mismo estado del mismo pago se aplica una sola vez
  insert into cobros.historial (pago_id, cuenta, estado, origen, mp_order_id, resultado)
  values (g.id, p_cuenta, p_estado, p_origen, p_mp_order_id, 'recibido')
  on conflict (pago_id, estado) where pago_id is not null do nothing;
  get diagnostics v_ins = row_count;
  if v_ins = 0 then
    -- otro cobro aprobado del mismo pago (otra order u otro pago de Mercado Pago que el ya aprobado): no se pierde como
    -- "repetido"; queda su rastro y su revisión. El pago no cambia.
    if p_estado = 'aprobado'
       and ((p_mp_order_id is not null and p_mp_order_id <> coalesce((select h.mp_order_id from cobros.historial h
                                                                      where h.pago_id = g.id and h.estado = 'aprobado'), p_mp_order_id))
            or (p_mp_pago_id is not null and g.mp_pago_id is not null and p_mp_pago_id <> g.mp_pago_id)) then
      insert into cobros.historial (pago_id, cuenta, estado, origen, mp_order_id, resultado, detalle)
      values (null, p_cuenta, p_estado, p_origen, p_mp_order_id, 'otro_cobro',
              jsonb_strip_nulls(jsonb_build_object('pago', g.id, 'mp_pago_id', p_mp_pago_id)));
      -- 007 (3): con otra order que no es de ningún pago, ese cobro queda como un pago propio para revisar (con su order),
      -- así la app lo muestra y lo puede devolver (la devolución apunta a esa order, no al pago bueno)
      if p_mp_order_id is not null and not exists (select 1 from cobros.pagos x where x.mp_order_id = p_mp_order_id) then
        insert into cobros.pagos (cuenta, objeto_id, abono_id, plan_codigo, pagador_id, concepto, forma, monto, moneda, estado,
                                  mp_order_id, mp_pago_id, aprobado_en, para_revisar, revisar_motivo)
        values (g.cuenta, g.objeto_id, g.abono_id, g.plan_codigo, g.pagador_id, g.concepto, 'puntual', coalesce(p_monto, g.monto),
                coalesce(p_moneda, g.moneda), 'aprobado', p_mp_order_id, p_mp_pago_id, coalesce(p_aprobado_en, now()), true, 'otro_cobro')
        returning * into g2;
        insert into cobros.historial (pago_id, cuenta, estado, origen, mp_order_id, resultado)
        values (g2.id, p_cuenta, 'aprobado', p_origen, p_mp_order_id, 'para_revisar');
        perform cobros_privado.abrir_revision(g2, 'otro_cobro', p_mp_order_id, p_monto, p_moneda);
      else
        perform cobros_privado.abrir_revision(g, 'otro_cobro', coalesce(p_mp_order_id, p_mp_pago_id), p_monto, p_moneda);
      end if;
      return jsonb_build_object('resultado', 'para_revisar', 'motivo', 'otro_cobro');
    end if;
    return jsonb_build_object('resultado', 'repetido');
  end if;

  v_order_antes := g.mp_order_id;

  if g.mp_order_id is not null and p_mp_order_id is not null and g.mp_order_id <> p_mp_order_id then
    v_motivo := 'otra_operacion';
  end if;
  if g.mp_order_id is null and p_mp_order_id is not null then
    update cobros.pagos set mp_order_id = p_mp_order_id where id = g.id;
    g.mp_order_id := p_mp_order_id;
  end if;

  if p_estado = 'aprobado' and g.estado in ('devuelto', 'contracargo') then
    -- un aprobado que llega después de la devolución o el contracargo (fuera de orden) solo deja el rastro
    update cobros.historial set resultado = 'ignorado_pago_' || g.estado where pago_id = g.id and estado = p_estado;
    return jsonb_build_object('resultado', 'anotado', 'motivo', 'pago_' || g.estado);
  end if;

  if p_estado = 'aprobado' then
    if v_motivo is null and (p_monto is distinct from g.monto or coalesce(p_moneda, 'ARS') <> g.moneda) then
      v_motivo := 'monto_distinto';
    end if;
    -- un rechazo y después un aprobado de la misma order (la persona reintentó en la misma página) o del mismo pago del
    -- débito (Mercado Pago reintentó la cuota) es un aprobado normal, no tardío
    if v_motivo is null and g.estado <> 'pendiente'
       and not (g.estado = 'rechazado'
                and ((v_order_antes is not null and v_order_antes = p_mp_order_id)
                     or (g.forma = 'debito' and g.mp_pago_id is not null and g.mp_pago_id = p_mp_pago_id))) then
      v_motivo := case when g.abono_id is not null and g.estado = 'vencido'
                         and exists (select 1 from cobros.pagos o where o.abono_id = g.abono_id and o.id <> g.id
                                     and o.creado_en > g.creado_en)
                       then 'reemplazado' else 'aprobado_tardio' end;
    end if;
    -- el pago tal como va a quedar aprobado (todavía sin guardar): lo que recibe el gancho
    g.aprobado_en := coalesce(p_aprobado_en, now());
    g.mp_pago_id := coalesce(p_mp_pago_id, g.mp_pago_id);
    if v_motivo is null then
      if g.abono_id is not null then
        v_r := cobros_privado.acreditar_abono(g);                     -- cuota por período (006): puede pedir revisar
      else
        v_r := coalesce(cobros_ganchos.al_aprobar(g), '{}'::jsonb);   -- lo que abre el pago lo decide la app
      end if;
      v_motivo := nullif(v_r->>'revisar', '');
    end if;

    if v_motivo is not null then
      update cobros.pagos set estado = 'aprobado', aprobado_en = g.aprobado_en, mp_pago_id = g.mp_pago_id,
             para_revisar = true, revisar_motivo = v_motivo, actualizado_en = now() where id = g.id;
      update cobros.historial set resultado = 'para_revisar' where pago_id = g.id and estado = p_estado;
      perform cobros_privado.abrir_revision(g, v_motivo, coalesce(p_mp_order_id, p_mp_pago_id), p_monto, p_moneda);
      return jsonb_build_object('resultado', 'para_revisar', 'motivo', v_motivo);
    end if;

    if g.objeto_id is not null then perform cobros_privado.borrar_primer_rechazo(g.cuenta, g.objeto_id); end if;
    update cobros.pagos set estado = 'aprobado', aprobado_en = g.aprobado_en, mp_pago_id = g.mp_pago_id,
           periodo_desde = (v_r->>'desde')::date, periodo_hasta = (v_r->>'hasta')::date,
           aplicado_en = now(), actualizado_en = now() where id = g.id;

  elsif p_estado = 'rechazado' then
    update cobros.pagos set estado = case when estado = 'pendiente' then 'rechazado' else estado end,
           actualizado_en = now() where id = g.id;
    if g.forma = 'debito' and g.objeto_id is not null then          -- la gracia de la app corre desde el primer rechazo
      update cobros.debitos set primer_rechazo_en = coalesce(primer_rechazo_en, now())
      where objeto_id = g.objeto_id and cuenta = g.cuenta and estado <> 'cancelado';
    end if;
    if g.abono_id is null then perform cobros_ganchos.al_cambiar(g, p_estado); end if;
    v_res := 'anotado';

  elsif p_estado in ('devuelto', 'contracargo') then
    if g.abono_id is not null then
      if g.estado = 'aprobado' and g.aplicado_en is not null then perform cobros_privado.restar_dias_abono(g); end if;
    else
      perform cobros_ganchos.al_cambiar(g, p_estado);                -- con la fila de antes del cambio
    end if;
    update cobros.pagos set estado = p_estado, actualizado_en = now() where id = g.id;

  elsif p_estado = 'vencido' then
    update cobros.pagos set estado = 'vencido', actualizado_en = now() where id = g.id and estado = 'pendiente';
    v_res := 'anotado';
  end if;

  update cobros.historial set resultado = v_res where pago_id = g.id and estado = p_estado;
  return jsonb_build_object('resultado', v_res);
end $$;

-- ---------------------------------------------------------------- permisos
revoke all on function cobros_privado.anotar_cambio_de_monto() from public, anon, authenticated, service_role;
revoke all on function cobros.anotar_falla_de_devolucion(uuid, integer),
  cobros.aplicar_pago(text, uuid, text, numeric, text, text, text, timestamptz, text, text)
  from public, anon, authenticated, service_role;
grant execute on function cobros.anotar_falla_de_devolucion(uuid, integer),
  cobros.aplicar_pago(text, uuid, text, numeric, text, text, text, timestamptz, text, text)
  to service_role;
