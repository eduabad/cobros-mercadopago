-- =====================================================================================
-- Paquete de cobro con Mercado Pago · base · 006 · abonos desde el servidor (24/11/2026)
-- Va DESPUÉS de 005, como toda función que se suma al paquete: nace cerrada para todos (disparador
-- cobros_cierra_funciones_nuevas de 005) y este archivo da sus permisos uno por uno al final.
-- Una base que ya tiene 001 a 005 se pone al día corriendo solo este archivo.
-- =====================================================================================
-- ---------------------------------------------------------------- solo el servidor: alta, baja y precio (programa del paquete)
-- El servidor las llama con el pagador que sacó de la sesión (nunca del pedido del navegador), como "Revisar pago".
-- Alta del abono de un pagador con el plan vigente (crear_abono). Errores: pagador_invalido, sin_plan, ya_tiene_abono.
create or replace function cobros.alta_de_abono(p_cuenta text, p_plan_codigo text, p_pagador uuid, p_objeto uuid default null)
returns uuid language plpgsql security definer set search_path = '' as $$
begin
  if p_pagador is null or not exists (select 1 from auth.users u where u.id = p_pagador) then raise exception 'pagador_invalido'; end if;
  return cobros_privado.crear_abono(p_cuenta, p_plan_codigo, p_pagador, p_objeto);
end $$;

-- Lo que el servidor necesita para dar de alta el débito de un abono: cuenta, pagador y el plan vigente hoy. Solo lee.
create or replace function cobros.datos_de_abono(p_abono uuid)
returns table (abono_id uuid, cuenta text, pagador_id uuid, plan_codigo text, plan_nombre text, precio numeric, moneda text)
language sql stable security definer set search_path = '' as $$
  select a.id, a.cuenta, a.pagador_id, a.plan_codigo, pl.nombre, pl.precio, pl.moneda
  from cobros.abonos a
  cross join lateral cobros_privado.plan_vigente(a.cuenta, a.plan_codigo,
                                                 cobros_privado.hoy(cobros_privado.zona_de(a.cuenta, a.plan_codigo))) pl
  where a.id = p_abono and pl.id is not null
$$;

-- Baja pedida por el dueño (p_pagador, de la sesión): pide cancelar en Mercado Pago los débitos del abono (cola de
-- pedidos) y, si está al día y fuera de la cortesía, deja la baja sin renovación (pedir_baja). Un abono de otro:
-- abono_inexistente. Devuelve {baja, motivo (no_al_dia | cortesia), pagado_hasta, ya, debitos}.
create or replace function cobros.baja_de_abono(p_abono uuid, p_pagador uuid, p_motivo text default 'baja')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare a cobros.abonos; n integer; v_hasta date; v_ya boolean; v_motivo text;
begin
  select x.* into a from cobros.abonos x where x.id = p_abono for update;
  if a.id is null or p_pagador is null or a.pagador_id is distinct from p_pagador then raise exception 'abono_inexistente'; end if;
  n := cobros_privado.pedir_mp('cancelar', coalesce(p_motivo, 'baja'),
         array(select d.id from cobros.debitos d where d.abono_id = a.id and d.estado <> 'cancelado'));
  begin
    select x.pagado_hasta, x.ya into v_hasta, v_ya from cobros_privado.pedir_baja(a.id) x;
  exception when raise_exception then
    if sqlerrm not in ('no_al_dia', 'cortesia') then raise; end if;
    v_motivo := sqlerrm;
  end;
  return jsonb_build_object('baja', v_motivo is null, 'motivo', v_motivo, 'pagado_hasta', coalesce(v_hasta, a.pagado_hasta),
                            'ya', coalesce(v_ya, false), 'debitos', n);
end $$;

-- Después de un cambio de precio (la tarea diaria, el día que rige): pide cambiar el monto en Mercado Pago de los
-- débitos activos o pausados de los abonos de ese plan que cobran otro monto que el precio vigente. No repite un pedido
-- pendiente con el mismo monto. Devuelve cuántos pidió.
create or replace function cobros.ajustar_debitos_al_precio(p_cuenta text, p_plan_codigo text)
returns integer language plpgsql security definer set search_path = '' as $$
declare pl cobros.planes;
begin
  pl := cobros_privado.plan_vigente(p_cuenta, p_plan_codigo, cobros_privado.hoy(cobros_privado.zona_de(p_cuenta, p_plan_codigo)));
  if pl.id is null then return 0; end if;
  return cobros_privado.pedir_mp('cambiar_monto', 'cambio_de_precio', array(
    select d.id from cobros.debitos d join cobros.abonos a on a.id = d.abono_id
    where a.cuenta = p_cuenta and a.plan_codigo = p_plan_codigo and d.estado in ('activo', 'pausado') and d.monto <> pl.precio
      and not exists (select 1 from cobros.pedidos_mp q where q.debito_id = d.id and q.estado = 'pendiente'
                      and q.tipo = 'cambiar_monto' and q.monto = pl.precio)), pl.precio);
end $$;

-- ---------------------------------------------------------------- permisos (solo el servidor)
revoke all on function cobros.alta_de_abono(text, text, uuid, uuid), cobros.datos_de_abono(uuid),
  cobros.baja_de_abono(uuid, uuid, text), cobros.ajustar_debitos_al_precio(text, text)
  from public, anon, authenticated, service_role;
grant execute on function cobros.alta_de_abono(text, text, uuid, uuid), cobros.datos_de_abono(uuid),
  cobros.baja_de_abono(uuid, uuid, text), cobros.ajustar_debitos_al_precio(text, text)
  to service_role;

-- =====================================================================================
-- Arreglos de la revisión del 24/11/2026 (A1, M1, M2, M4 y reintento de devoluciones). Reemplazan dos funciones de 004
-- (con la misma firma) y suman una tabla y tres funciones. Como todo lo de este archivo, va después de 005.
-- =====================================================================================

-- ---------------------------------------------------------------- M4: número de intento del alta de un débito
-- La clave para no duplicar el alta en Mercado Pago lleva este número: una nueva alta después de una baja no recibe el
-- débito viejo. El servidor pide un número nuevo por cada alta (bajo el candado del abono).
create table cobros.altas_de_debito (
  abono_id uuid primary key references cobros.abonos(id) on delete cascade,
  intentos integer not null default 0 check (intentos >= 0),
  ultimo_en timestamptz not null default now()
);
alter table cobros.altas_de_debito enable row level security;
revoke all on cobros.altas_de_debito from public, anon, authenticated;
grant select on cobros.altas_de_debito to service_role;

create or replace function cobros.nuevo_intento_de_debito(p_abono uuid) returns integer
language plpgsql security definer set search_path = '' as $$
declare n integer;
begin
  if not exists (select 1 from cobros.abonos a where a.id = p_abono) then raise exception 'abono_inexistente'; end if;
  insert into cobros.altas_de_debito as x (abono_id, intentos, ultimo_en) values (p_abono, 1, now())
  on conflict (abono_id) do update set intentos = x.intentos + 1, ultimo_en = now()
  returning intentos into n;
  return n;
end $$;

-- ---------------------------------------------------------------- A1, M1 y M2: cuotas de débito que no se suman
-- Reemplaza la de 004. Una cuota de DÉBITO de un abono no se suma y queda para revisar (para devolverla) si:
--   * el abono tiene la baja pedida ('cobro_tras_baja'): la cuota no anula la baja (un pago puntual sí, como antes);
--   * su débito está cancelado o tiene pedida la cancelación ('debito_cancelado'; también el débito repetido de M1);
--   * cobra menos que el precio vigente del plan ('monto_menor_al_precio').
-- En esos casos no corre el "pagado hasta" y devuelve {"revisar": motivo}: aplicar_pago (reemplazada abajo) deja el pago
-- para revisar, abre su revisión y contesta 'para_revisar', como con el gancho al_aprobar de la app.
create or replace function cobros_privado.acreditar_abono(p_pago cobros.pagos) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  a cobros.abonos; pl cobros.planes; v_zona text; v_hoy date; v_creado date; v_aprob date; v_desde date; v_hasta date;
  v_motivo text;
begin
  select x.* into a from cobros.abonos x where x.id = p_pago.abono_id for update;
  v_zona := cobros_privado.zona_de(a.cuenta, a.plan_codigo);
  v_hoy := cobros_privado.hoy(v_zona);
  v_creado := (p_pago.creado_en at time zone v_zona)::date;
  pl := cobros_privado.plan_vigente(a.cuenta, coalesce(p_pago.plan_codigo, a.plan_codigo), v_creado);
  if pl.id is null then
    select p.* into pl from cobros.planes p where p.cuenta = a.cuenta and p.codigo = coalesce(p_pago.plan_codigo, a.plan_codigo)
    order by p.rige_desde limit 1;
  end if;
  if p_pago.forma = 'debito' then
    v_motivo := case
      when a.baja_pedida_en is not null then 'cobro_tras_baja'
      when exists (select 1 from cobros.debitos d where d.mp_suscripcion_id = p_pago.mp_suscripcion_id
                   and (d.estado = 'cancelado'
                        or exists (select 1 from cobros.pedidos_mp q where q.debito_id = d.id and q.tipo = 'cancelar'
                                   and q.estado in ('pendiente', 'hecho', 'fallido')))) then 'debito_cancelado'
      when pl.id is not null and p_pago.monto < pl.precio then 'monto_menor_al_precio'
    end;
    if v_motivo is not null then
      -- un débito que sigue cobrando después de la baja (también uno que estaba sin autorizar al pedirla) se manda a
      -- cancelar; pedir_mp no repite si ya tiene un "cancelar" pendiente o hecho
      if v_motivo = 'cobro_tras_baja' then
        perform cobros_privado.pedir_mp('cancelar', 'cobro_tras_baja',
          array(select d.id from cobros.debitos d where d.mp_suscripcion_id = p_pago.mp_suscripcion_id));
      end if;
      return jsonb_build_object('revisar', v_motivo);   -- aplicar_pago (006) lo deja para revisar
    end if;
  end if;
  v_aprob := least(v_hoy, greatest(v_creado, coalesce((p_pago.aprobado_en at time zone v_zona)::date, v_hoy)));
  v_desde := greatest(a.pagado_hasta + 1, v_aprob);
  v_hasta := cobros_privado.periodo_hasta(v_desde, coalesce(pl.duracion, 30), coalesce(pl.duracion_en, 'dias'));
  update cobros.abonos set pagado_hasta = v_hasta, prueba = false,
         baja_pedida_en = case when baja_pedida_en is not null and p_pago.creado_en > baja_pedida_en then null else baja_pedida_en end,
         actualizado_en = now()
  where id = a.id;
  return jsonb_build_object('desde', v_desde, 'hasta', v_hasta);
end $$;

-- ---------------------------------------------------------------- M1: un solo débito activo por abono
-- Reemplaza la de 004 (misma firma). Si al dar de alta un débito el abono ya tiene otro activo o pausado, el nuevo se
-- anota igual (existe en Mercado Pago), se pide su cancelación por la cola y queda el rastro 'debito_repetido'. Si
-- llega a cobrar antes de cancelarse, su cuota queda para revisar ('debito_cancelado').
create or replace function cobros.registrar_debito_de_abono(p_cuenta text, p_abono uuid, p_mp_suscripcion_id text,
  p_monto numeric, p_estado text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare a cobros.abonos; pl cobros.planes; v_id uuid; v_otro uuid;
begin
  select x.* into a from cobros.abonos x where x.id = p_abono and x.cuenta = p_cuenta for update;
  if a.id is null then raise exception 'abono_inexistente'; end if;
  if exists (select 1 from cobros.debitos x where x.mp_suscripcion_id = p_mp_suscripcion_id
             and (x.cuenta <> p_cuenta or x.abono_id is distinct from p_abono)) then
    raise exception 'cuenta_distinta';
  end if;
  update cobros.debitos set estado = p_estado, monto = p_monto, baja_en = case when p_estado = 'cancelado' then now() end
  where mp_suscripcion_id = p_mp_suscripcion_id returning id into v_id;
  if v_id is not null then return v_id; end if;
  select d.id into v_otro from cobros.debitos d
  where d.abono_id = a.id and d.estado in ('activo', 'pausado') order by d.alta_en limit 1;
  pl := cobros_privado.plan_vigente(a.cuenta, a.plan_codigo, cobros_privado.hoy(cobros_privado.zona_de(a.cuenta, a.plan_codigo)));
  insert into cobros.debitos (cuenta, abono_id, pagador_id, concepto, moneda, mp_suscripcion_id, estado, monto)
  values (a.cuenta, a.id, a.pagador_id, coalesce(pl.nombre, a.plan_codigo), coalesce(pl.moneda, 'ARS'),
          p_mp_suscripcion_id, p_estado, p_monto)
  returning id into v_id;
  if v_otro is not null and p_estado <> 'cancelado' then
    perform cobros_privado.pedir_mp('cancelar', 'debito_repetido', array[v_id]);
    insert into cobros.historial (pago_id, cuenta, estado, origen, resultado, detalle)
    values (null, a.cuenta, p_estado, 'interno', 'debito_repetido',
            jsonb_build_object('abono', a.id, 'debito', v_id, 'otro', v_otro, 'mp_suscripcion_id', p_mp_suscripcion_id));
  end if;
  return v_id;
end $$;

-- ---------------------------------------------------------------- A1: la cancelación de un débito nunca se abandona
-- Para la tarea diaria (por una función de la app): vuelve a 'pendiente', con los intentos en 0, el último pedido de
-- cancelar que quedó 'fallido' de cada débito que no está cancelado (y sin otro "cancelar" pendiente o hecho). Así la
-- cola lo sigue intentando todos los días. Devuelve cuántos repuso.
create or replace function cobros_privado.reponer_cancelaciones_fallidas() returns integer
language plpgsql security definer set search_path = '' as $$
declare n integer;
begin
  update cobros.pedidos_mp q set estado = 'pendiente', intentos = 0, hecho_en = null,
         ultimo_error = left('repuesto: ' || coalesce(q.ultimo_error, ''), 500)
  where q.tipo = 'cancelar' and q.estado = 'fallido'
    and q.id = (select max(q3.id) from cobros.pedidos_mp q3 where q3.debito_id = q.debito_id and q3.tipo = 'cancelar' and q3.estado = 'fallido')
    and exists (select 1 from cobros.debitos d where d.id = q.debito_id and d.estado <> 'cancelado')
    and not exists (select 1 from cobros.pedidos_mp q2 where q2.debito_id = q.debito_id and q2.tipo = 'cancelar'
                    and q2.estado in ('pendiente', 'hecho'));
  get diagnostics n = row_count;
  return n;
end $$;

-- ---------------------------------------------------------------- devoluciones que hay que reintentar
-- Solo el servidor: devoluciones de una cuenta que siguen 'pedida' hace más de un minuto (Mercado Pago falló o no
-- contestó), las más viejas primero. El servidor las reintenta con hacerDevolucion (mismo id: no duplica).
create or replace function cobros.devoluciones_pendientes(p_cuenta text, p_limite integer default 20)
returns setof cobros.devoluciones language sql stable security definer set search_path = '' as $$
  select v.* from cobros.devoluciones v
  where v.cuenta = p_cuenta and v.estado = 'pedida' and v.creado_en < now() - interval '1 minute'
  order by v.creado_en limit least(greatest(coalesce(p_limite, 20), 1), 100)
$$;

-- ---------------------------------------------------------------- aplicar_pago: la cuota de un abono también puede quedar para revisar
-- Reemplaza la de 002 con la misma firma. Único cambio: el {"revisar": motivo} que devuelve acreditar_abono se trata
-- igual que el del gancho al_aprobar (pago para revisar, su revisión y la respuesta 'para_revisar' con el motivo).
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

-- ---------------------------------------------------------------- volver a activar un abono con la baja pedida
-- Solo el servidor, con el pagador de la sesión: saca la baja sin renovación (la persona vuelve a pagar con débito).
-- La llama altaDeDebito antes de crear el débito. Devuelve si había una baja. Un abono de otro: abono_inexistente.
create or replace function cobros.retomar_abono(p_abono uuid, p_pagador uuid) returns boolean
language plpgsql security definer set search_path = '' as $$
declare a cobros.abonos;
begin
  select x.* into a from cobros.abonos x where x.id = p_abono for update;
  if a.id is null or p_pagador is null or a.pagador_id is distinct from p_pagador then raise exception 'abono_inexistente'; end if;
  if a.baja_pedida_en is null then return false; end if;
  update cobros.abonos set baja_pedida_en = null, actualizado_en = now() where id = a.id;
  return true;
end $$;

-- ---------------------------------------------------------------- permisos de los arreglos
revoke all on function cobros.nuevo_intento_de_debito(uuid), cobros.registrar_debito_de_abono(text, uuid, text, numeric, text),
  cobros.devoluciones_pendientes(text, integer)
  from public, anon, authenticated, service_role;
grant execute on function cobros.nuevo_intento_de_debito(uuid), cobros.registrar_debito_de_abono(text, uuid, text, numeric, text),
  cobros.devoluciones_pendientes(text, integer)
  to service_role;
revoke all on function cobros.aplicar_pago(text, uuid, text, numeric, text, text, text, timestamptz, text, text),
  cobros.retomar_abono(uuid, uuid)
  from public, anon, authenticated, service_role;
grant execute on function cobros.aplicar_pago(text, uuid, text, numeric, text, text, text, timestamptz, text, text),
  cobros.retomar_abono(uuid, uuid)
  to service_role;
