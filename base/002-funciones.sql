-- =====================================================================================
-- Paquete de cobro con Mercado Pago · base · 002 · funciones (forma por objeto) y disparador sobre auth.users
-- Todas security definer con search_path vacío. Las de cobros solo las ejecuta el servidor (service_role), después de
-- validar la firma del aviso y de CONSULTAR a Mercado Pago: nunca se aplica el cuerpo del aviso.
-- Las de cobros_privado las usan las funciones de la app; nadie las ejecuta directo. Los permisos están en 005.
-- Lo que depende del negocio lo hace la app en los ganchos (003): qué abre un pago, qué pasa al devolverlo, avisos.
-- =====================================================================================

-- ---------------------------------------------------------------- fecha del día en una zona
create or replace function cobros_privado.hoy(p_zona text) returns date
language sql stable security definer set search_path = '' as $$
  select (now() at time zone coalesce(p_zona, 'America/Argentina/Buenos_Aires'))::date
$$;

-- ---------------------------------------------------------------- cola de pedidos a Mercado Pago
-- Un pedido por débito que no esté cancelado. El pedido nuevo anula ("reemplazado") a los pendientes del mismo débito
-- con los que choca (pausar/reanudar entre sí, cambiar_monto con cambiar_monto, cancelar con todos), y después de un
-- "cancelar" pendiente o hecho no se pide nada más para ese débito. Los débitos se bloquean para que dos pedidos no se
-- crucen. Cada pedido lleva la cuenta de su débito (con ella el servidor elige la credencial).
create or replace function cobros_privado.pedir_mp(p_tipo text, p_motivo text, p_debitos uuid[], p_monto numeric default null)
returns integer language plpgsql security definer set search_path = '' as $$
declare n integer; v_ids uuid[];
begin
  perform 1 from cobros.debitos d where d.id = any(coalesce(p_debitos, '{}'::uuid[])) order by d.id for update;
  select array_agg(d.id) into v_ids from cobros.debitos d
  where d.id = any(coalesce(p_debitos, '{}'::uuid[])) and d.estado <> 'cancelado'
    and not exists (select 1 from cobros.pedidos_mp q
                    where q.debito_id = d.id and q.tipo = 'cancelar' and q.estado in ('pendiente', 'hecho'));
  if v_ids is null then return 0; end if;
  update cobros.pedidos_mp q set estado = 'reemplazado', hecho_en = now()
  where q.estado = 'pendiente' and q.debito_id = any(v_ids)
    and (p_tipo = 'cancelar'
         or (p_tipo = 'cambiar_monto' and q.tipo = 'cambiar_monto')
         or (p_tipo in ('pausar', 'reanudar') and q.tipo in ('pausar', 'reanudar')));
  insert into cobros.pedidos_mp (cuenta, tipo, motivo, debito_id, mp_suscripcion_id, monto)
  select d.cuenta, p_tipo, p_motivo, d.id, d.mp_suscripcion_id, p_monto
  from cobros.debitos d where d.id = any(v_ids);
  get diagnostics n = row_count;
  return n;
end $$;

-- ¿Hay pedidos esperando al servidor? (la app avisa al servidor cuando da verdadero)
create or replace function cobros_privado.hay_pedidos_pendientes() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from cobros.pedidos_mp q where q.estado = 'pendiente')
$$;

-- Solo el servidor: pedidos pendientes, en orden. De cada débito sale solo el pendiente más viejo; el siguiente sale
-- cuando ese se hizo, quedó fallido o fue reemplazado. Así un reintento viejo nunca se hace después de uno nuevo.
create or replace function cobros.pedidos_pendientes(p_limite integer default 50) returns setof cobros.pedidos_mp
language sql stable security definer set search_path = '' as $$
  select q.* from cobros.pedidos_mp q where q.estado = 'pendiente'
    and not exists (select 1 from cobros.pedidos_mp q2
                    where q2.debito_id = q.debito_id and q2.estado = 'pendiente' and q2.id < q.id)
  order by q.id limit least(greatest(coalesce(p_limite, 50), 1), 200)
$$;

-- Solo el servidor: confirma un pedido hecho en Mercado Pago, o anota el error. A los 10 intentos queda "fallido" y se
-- llama al gancho pedido_fallido. Un pedido reemplazado mientras se hacía da 'pedido_inexistente' (hay uno más nuevo).
create or replace function cobros.confirmar_pedido(p_pedido bigint, p_ok boolean, p_error text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare q cobros.pedidos_mp;
begin
  select x.* into q from cobros.pedidos_mp x where x.id = p_pedido and x.estado = 'pendiente' for update;
  if q.id is null then raise exception 'pedido_inexistente'; end if;
  update cobros.pedidos_mp
  set intentos = intentos + 1,
      estado = case when p_ok then 'hecho' when intentos + 1 >= 10 then 'fallido' else 'pendiente' end,
      ultimo_error = case when p_ok then null else left(coalesce(p_error, 'sin detalle'), 500) end,
      hecho_en = case when p_ok then now() end
  where id = q.id
  returning * into q;
  if q.estado = 'fallido' then
    perform cobros_ganchos.pedido_fallido(q);
  end if;
end $$;

-- ---------------------------------------------------------------- abrir un pago (lo usa la acción "pagar" de la app)
-- Una sola página pendiente por objeto y cuenta: se reusa si tiene el mismo monto y le quedan más de p_reusar_si_quedan
-- (2 horas). Si no, los pendientes de ese objeto pasan a vencidos y se crea uno nuevo. Devuelve el pago y, si se
-- reemplazó uno que ya tenía order en Mercado Pago, su número (reemplazado_mp_order_id): el servidor la cancela.
-- Si otro pedido creó el pendiente al mismo tiempo (índice pagos_un_pendiente_por_objeto), devuelve ese.
create or replace function cobros_privado.abrir_pago(p_cuenta text, p_objeto uuid, p_pagador uuid, p_concepto text,
  p_monto numeric, p_moneda text default 'ARS', p_reusar_si_quedan interval default interval '2 hours')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare g cobros.pagos; v_reemplazado text;
begin
  if p_objeto is null then raise exception 'objeto_invalido'; end if;
  -- 'NaN' pasa "> 0" en Postgres (es mayor que todo número): se rechaza aparte, como el vacío y el cero
  if p_monto is null or p_monto = 'NaN' or p_monto <= 0 then raise exception 'monto_invalido'; end if;
  select x.* into g from cobros.pagos x
  where x.cuenta = p_cuenta and x.objeto_id = p_objeto and x.estado = 'pendiente' and x.monto = p_monto
    and (x.pagina_vence_en is null or x.pagina_vence_en > now() + coalesce(p_reusar_si_quedan, interval '2 hours'))
  order by x.creado_en desc limit 1;
  if g.id is null then
    with v as (
      update cobros.pagos set estado = 'vencido', actualizado_en = now()
      where cuenta = p_cuenta and objeto_id = p_objeto and estado = 'pendiente'
      returning mp_order_id, creado_en)
    select v.mp_order_id into v_reemplazado from v where v.mp_order_id is not null order by v.creado_en desc limit 1;
    begin
      insert into cobros.pagos (cuenta, objeto_id, pagador_id, concepto, forma, monto, moneda)
      values (p_cuenta, p_objeto, p_pagador, p_concepto, 'puntual', p_monto, coalesce(p_moneda, 'ARS')) returning * into g;
    exception when unique_violation then
      select x.* into g from cobros.pagos x
      where x.cuenta = p_cuenta and x.objeto_id = p_objeto and x.estado = 'pendiente' and x.forma = 'puntual';
      v_reemplazado := null;
    end;
  end if;
  return to_jsonb(g) || jsonb_build_object('reemplazado_mp_order_id', v_reemplazado);
end $$;

-- Solo el servidor: guarda la order creada en Mercado Pago para un pago pendiente.
create or replace function cobros.registrar_order(p_pago uuid, p_mp_order_id text, p_pagina_url text, p_vence_en timestamptz)
returns void language plpgsql security definer set search_path = '' as $$
begin
  update cobros.pagos set mp_order_id = p_mp_order_id, pagina_url = p_pagina_url, pagina_vence_en = p_vence_en,
                          actualizado_en = now()
  where id = p_pago and estado = 'pendiente' and (mp_order_id is null or mp_order_id = p_mp_order_id);
  if not found then raise exception 'pago_inexistente'; end if;
end $$;

-- Páginas de pago vencidas (la app la llama una vez por día). Devuelve cuántas venció.
create or replace function cobros_privado.vencer_paginas() returns integer
language plpgsql security definer set search_path = '' as $$
declare n integer;
begin
  update cobros.pagos set estado = 'vencido', actualizado_en = now()
  where estado = 'pendiente' and pagina_vence_en is not null and pagina_vence_en < now();
  get diagnostics n = row_count;
  return n;
end $$;

-- ---------------------------------------------------------------- débito automático
-- Solo el servidor: alta o cambio de estado del débito de un objeto. El débito de otra cuenta no se toca
-- ('cuenta_distinta'). El cambio de estado de un débito que ya existe se anota aunque el objeto ya no exista. El alta
-- pregunta al gancho objeto_de_debito si el objeto acepta débito y quién paga (sin respuesta: 'objeto_inexistente').
create or replace function cobros.registrar_debito(p_cuenta text, p_objeto uuid, p_mp_suscripcion_id text, p_monto numeric, p_estado text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v jsonb;
begin
  if not exists (select 1 from cobros.cuentas k where k.codigo = p_cuenta) then raise exception 'cuenta_invalida'; end if;
  if exists (select 1 from cobros.debitos x where x.mp_suscripcion_id = p_mp_suscripcion_id and x.cuenta <> p_cuenta) then
    raise exception 'cuenta_distinta';
  end if;
  update cobros.debitos set estado = p_estado, monto = p_monto,
    baja_en = case when p_estado = 'cancelado' then now() end
  where mp_suscripcion_id = p_mp_suscripcion_id and cuenta = p_cuenta
    and (objeto_id = p_objeto or (objeto_id is null and abono_id is null))
  returning id into v_id;
  if v_id is not null then return v_id; end if;
  v := case when p_objeto is null then null else cobros_ganchos.objeto_de_debito(p_cuenta, p_objeto) end;
  if v is null or nullif(btrim(coalesce(v->>'concepto', '')), '') is null then raise exception 'objeto_inexistente'; end if;
  insert into cobros.debitos (cuenta, objeto_id, pagador_id, concepto, moneda, mp_suscripcion_id, estado, monto)
  values (p_cuenta, p_objeto, (v->>'pagador')::uuid, left(v->>'concepto', 200), coalesce(v->>'moneda', 'ARS'),
          p_mp_suscripcion_id, p_estado, p_monto)
  on conflict (mp_suscripcion_id) do update set estado = excluded.estado, monto = excluded.monto,
    baja_en = case when excluded.estado = 'cancelado' then now() end
  where cobros.debitos.cuenta = excluded.cuenta
  returning id into v_id;
  if v_id is null then raise exception 'cuenta_distinta'; end if;
  return v_id;
end $$;

-- El primer rechazo de los débitos de un objeto se borra cuando se acredita un pago (la app puede llamarla en el
-- momento exacto de su regla; aplicar_pago la llama igual después de acreditar).
create or replace function cobros_privado.borrar_primer_rechazo(p_cuenta text, p_objeto uuid) returns void
language sql security definer set search_path = '' as $$
  update cobros.debitos set primer_rechazo_en = null
  where objeto_id = p_objeto and cuenta = p_cuenta and primer_rechazo_en is not null
$$;

-- Cobro de Mercado Pago de un débito que no existe o que no tiene objeto ni abono: un solo llamado al gancho por cobro
-- aprobado, aunque llegue más de una vez. aplicar_pago la llama antes de anotar el rastro.
create or replace function cobros_privado.cobro_huerfano(p_cuenta text, p_estado text, p_monto numeric,
  p_aprobado_en timestamptz, p_mp_pago_id text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_estado is distinct from 'aprobado' then return; end if;
  if p_mp_pago_id is not null then
    perform pg_advisory_xact_lock(hashtextextended('cobro_huerfano:' || p_mp_pago_id, 0));
    if exists (select 1 from cobros.historial e
               where e.pago_id is null and e.detalle->>'mp_pago_id' = p_mp_pago_id and e.estado = 'aprobado'
                 and e.resultado in ('debito_inexistente', 'debito_sin_objeto')) then
      return;
    end if;
  end if;
  perform cobros_ganchos.cobro_huerfano(p_cuenta, p_estado, p_monto, p_aprobado_en, p_mp_pago_id);
end $$;

-- ---------------------------------------------------------------- aplicar lo que consultó el servidor
-- p_pago = referencia propia (el id del pago); para una cuota del débito, p_pago vacío y p_mp_suscripcion_id.
-- Resultados: aplicado, anotado, repetido, para_revisar (con motivo), rechazado (cuenta_distinta), pago_inexistente,
-- debito_inexistente, debito_sin_objeto. Si un gancho falla, falla toda la llamada (el servidor contesta 500 y
-- Mercado Pago reintenta).
create or replace function cobros.aplicar_pago(
  p_cuenta text, p_pago uuid, p_estado text, p_monto numeric, p_moneda text,
  p_mp_order_id text default null, p_mp_pago_id text default null, p_aprobado_en timestamptz default null,
  p_mp_suscripcion_id text default null, p_origen text default 'aviso')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  g cobros.pagos; d cobros.debitos; v_ins integer; v_res text := 'aplicado'; v_motivo text; v_r jsonb; v_order_antes text;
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
      insert into cobros.pagos (cuenta, objeto_id, abono_id, plan_codigo, pagador_id, concepto, forma, monto, moneda,
                                mp_pago_id, mp_suscripcion_id)
      select d.cuenta, d.objeto_id, d.abono_id, ab.plan_codigo, d.pagador_id, d.concepto, 'debito', d.monto, d.moneda,
             p_mp_pago_id, p_mp_suscripcion_id
      from (select 1) uno left join cobros.abonos ab on ab.id = d.abono_id
      returning * into g;
    end if;
    p_pago := g.id;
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
      perform cobros_privado.abrir_revision(g, 'otro_cobro', coalesce(p_mp_order_id, p_mp_pago_id), p_monto, p_moneda);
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
        v_r := cobros_privado.acreditar_abono(g);                     -- cuota por período (004)
      else
        v_r := coalesce(cobros_ganchos.al_aprobar(g), '{}'::jsonb);   -- lo que abre el pago lo decide la app
        v_motivo := nullif(v_r->>'revisar', '');
      end if;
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

-- Solo el servidor: error permanente de Mercado Pago al consultar una operación (400 o 404). Solo deja el rastro, una
-- vez por cuenta, operación y código: no toca pagos. Devuelve 'anotado' o 'repetido'.
create or replace function cobros.registrar_error(p_cuenta text, p_origen text, p_mp_ref text, p_detalle text)
returns text language plpgsql security definer set search_path = '' as $$
declare v_id bigint;
begin
  if not exists (select 1 from cobros.cuentas k where k.codigo = p_cuenta) then raise exception 'cuenta_invalida'; end if;
  insert into cobros.historial (pago_id, cuenta, estado, origen, mp_order_id, resultado, detalle)
  values (null, p_cuenta, 'error', coalesce(p_origen, 'consulta'), left(p_mp_ref, 80), 'error_medio',
          jsonb_build_object('codigo', left(coalesce(p_detalle, 'sin_detalle'), 40)))
  on conflict (cuenta, mp_order_id, (detalle->>'codigo')) where resultado = 'error_medio' do nothing
  returning id into v_id;
  return case when v_id is null then 'repetido' else 'anotado' end;
end $$;

-- ---------------------------------------------------------------- devoluciones
-- Para las funciones de la app: pide la devolución de un pago (una abierta por objeto y una por pago: 'ya_pedida').
-- Solo de un pago aprobado ('pago_no_aprobado') y por hasta lo cobrado menos lo ya devuelto ('monto_invalido').
create or replace function cobros_privado.pedir_devolucion(p_pago uuid, p_monto numeric, p_motivo text, p_pedida_por uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_pago cobros.pagos; v_devuelto numeric;
begin
  select x.* into v_pago from cobros.pagos x where x.id = p_pago for update;
  if v_pago.id is null then raise exception 'pago_inexistente'; end if;
  if v_pago.estado <> 'aprobado' then raise exception 'pago_no_aprobado'; end if;
  select coalesce(sum(v.monto), 0) into v_devuelto from cobros.devoluciones v where v.pago_id = v_pago.id and v.estado in ('hecha', 'manual');
  if p_monto is null or p_monto <= 0 or p_monto > v_pago.monto - v_devuelto then raise exception 'monto_invalido'; end if;
  begin
    insert into cobros.devoluciones (cuenta, objeto_id, pago_id, pagador_id, monto, motivo, estado, pedida_por)
    select g.cuenta, g.objeto_id, g.id, g.pagador_id, p_monto, p_motivo, 'pedida', p_pedida_por
    from cobros.pagos g where g.id = p_pago
    returning id into v_id;
  exception when unique_violation then raise exception 'ya_pedida';
  end;
  if v_id is null then raise exception 'pago_inexistente'; end if;
  return v_id;
end $$;

-- Solo el servidor: resultado de la devolución pedida a Mercado Pago (hecha, falta de saldo o hecha a mano).
-- Hecha o manual: el pago pasa a devuelto (si es de un abono, se restan sus días), solo si estaba aprobado; si no (por
-- ejemplo, ya tuvo un contracargo), no se pisa su estado y queda el rastro. Después, el gancho de la app.
create or replace function cobros.registrar_devolucion(p_devolucion uuid, p_estado text, p_mp_devolucion_id text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v cobros.devoluciones; g cobros.pagos;
begin
  if p_estado not in ('hecha', 'fallo_saldo', 'manual') then raise exception 'estado_invalido'; end if;
  select x.* into v from cobros.devoluciones x where x.id = p_devolucion for update;
  if v.id is null or v.estado in ('hecha', 'manual') then raise exception 'devolucion_inexistente'; end if;
  update cobros.devoluciones set estado = p_estado, mp_devolucion_id = coalesce(p_mp_devolucion_id, mp_devolucion_id),
         hecha_en = case when p_estado in ('hecha', 'manual') then now() end where id = v.id
  returning * into v;
  if p_estado in ('hecha', 'manual') then
    select x.* into g from cobros.pagos x where x.id = v.pago_id for update;
    if g.estado = 'aprobado' then
      if g.abono_id is not null and g.aplicado_en is not null then perform cobros_privado.restar_dias_abono(g); end if;
      update cobros.pagos set estado = 'devuelto', actualizado_en = now() where id = g.id;
    else
      insert into cobros.historial (pago_id, cuenta, estado, origen, mp_order_id, resultado, detalle)
      values (null, v.cuenta, 'devuelto', 'interno', g.mp_order_id, 'devolucion_con_pago_' || coalesce(g.estado, 'inexistente'),
              jsonb_build_object('pago', v.pago_id, 'devolucion', v.id));
    end if;
  end if;
  perform cobros_ganchos.devolucion_resuelta(v, p_estado);
end $$;

-- ---------------------------------------------------------------- candados
-- Solo el servidor: toma el candado si está libre o vencido; devuelve la ficha (o vacío si lo tiene otro).
create or replace function cobros.tomar_candado(p_nombre text, p_segundos integer) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v uuid;
begin
  if p_segundos is null or p_segundos not between 1 and 3600 then raise exception 'segundos_invalidos'; end if;
  insert into cobros.candados as k (nombre, ficha, vence_en, tomado_en)
  values (p_nombre, gen_random_uuid(), now() + make_interval(secs => p_segundos), now())
  on conflict (nombre) do update set ficha = excluded.ficha, vence_en = excluded.vence_en, tomado_en = excluded.tomado_en
  where k.vence_en <= now()
  returning ficha into v;
  return v;
end $$;

-- Solo el servidor: suelta el candado si la ficha es la suya. Devuelve si lo soltó.
create or replace function cobros.soltar_candado(p_nombre text, p_ficha uuid) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  delete from cobros.candados where nombre = p_nombre and ficha = p_ficha;
  return found;
end $$;

-- ---------------------------------------------------------------- borrado de una cuenta de usuario
-- Si la cuenta se borra por cualquier camino, ANTES del borrado se pide cancelar sus débitos en Mercado Pago (después
-- quedan sin dueño). Si algo falla, NO frena el borrado: deja el rastro en el historial y sigue; siempre devuelve la fila.
create or replace function cobros_privado.al_borrar_usuario() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  begin
    perform cobros_privado.pedir_mp('cancelar', 'cuenta_borrada',
      array(select d.id from cobros.debitos d where d.pagador_id = old.id and d.estado <> 'cancelado'));
  exception when others then
    begin
      insert into cobros.historial (pago_id, cuenta, estado, origen, resultado, detalle)
      values (null, null, 'error', 'interno', 'error_al_borrar_usuario', jsonb_build_object('usuario', old.id, 'error', sqlstate));
    exception when others then null;
    end;
  end;
  return old;
end $$;

drop trigger if exists cobros_al_borrar_usuario on auth.users;
create trigger cobros_al_borrar_usuario before delete on auth.users for each row execute function cobros_privado.al_borrar_usuario();
