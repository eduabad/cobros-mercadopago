-- =====================================================================================
-- Paquete de cobro con Mercado Pago · pruebas del paquete solo (sin ninguna app)
-- Se corre DESPUÉS de 001 a 008, en la misma base (o en una copia con los esquemas renombrados: probar-copia-base.mjs).
-- Usa una "app de prueba": una tabla temporal de objetos y ganchos de prueba que se crean dentro de la transacción.
-- Crea usuarios de prueba en auth.users. Todo se deshace al final: el resultado sale como error, a propósito:
--   "RESULTADO: X de Y bien | FALLAS: ..."
-- =====================================================================================

create temp table res (orden serial, num text, estado text, detalle text) on commit drop;
create temp table objetos (id uuid primary key, estado text not null default 'libre', pagador uuid, acepta_debito boolean not null default false)
  on commit drop;
create temp table llamadas (n serial, que text, dato jsonb) on commit drop;

-- Una persona entra con una sesión viva en auth.sessions, como con un pase de verdad (si no tiene, se le crea una).
-- Con p_sesion se elige la sesión: una que no existe simula la sesión cerrada (S1).
create function pg_temp.como(p_quien uuid, p_sesion uuid default null) returns void language plpgsql as $f$
begin
  execute 'reset role';
  if p_quien is null then
    perform set_config('request.jwt.claims', '{"role":"anon"}', true); execute 'set local role anon';
  elsif p_quien = '00000000-0000-0000-0000-0000000000ff' then
    perform set_config('request.jwt.claims', '{"role":"service_role"}', true); execute 'set local role service_role';
  else
    if p_sesion is null then
      select s.id into p_sesion from auth.sessions s
      where s.user_id = p_quien and (s.not_after is null or s.not_after > now()) order by s.created_at limit 1;
      if p_sesion is null and exists (select 1 from auth.users u where u.id = p_quien) then
        p_sesion := gen_random_uuid();
        insert into auth.sessions (id, user_id, created_at, updated_at) values (p_sesion, p_quien, now(), now());
      end if;
    end if;
    perform set_config('request.jwt.claims', json_build_object('sub', p_quien, 'role', 'authenticated', 'session_id', p_sesion)::text, true);
    execute 'set local role authenticated';
  end if;
end $f$;

create function pg_temp.p(p_num text, p_quien uuid, p_sql text, p_espera text) returns void language plpgsql as $f$
declare v_estado text; v_msg text;
begin
  perform pg_temp.como(p_quien);
  begin
    execute p_sql;
    execute 'reset role'; perform set_config('request.jwt.claims', '', true);
    if p_espera = 'ok' then insert into res (num, estado) values (p_num, 'bien');
    else insert into res (num, estado, detalle) values (p_num, 'falla', 'se pudo y no debía'); end if;
  exception when others then
    v_estado := sqlstate; v_msg := sqlerrm;
    execute 'reset role'; perform set_config('request.jwt.claims', '', true);
    if p_espera <> 'ok' and (p_espera = v_estado or p_espera = v_msg) then insert into res (num, estado) values (p_num, 'bien');
    else insert into res (num, estado, detalle) values (p_num, 'falla', v_estado || ' ' || v_msg); end if;
  end;
end $f$;

create function pg_temp.chk(p_num text, p_bien boolean, p_detalle text) returns void language sql as $f$
  insert into res (num, estado, detalle) values (p_num, case when coalesce(p_bien, false) then 'bien' else 'falla' end,
                                                  case when coalesce(p_bien, false) then null else p_detalle end)
$f$;

-- Error de una orden como dueño (vacío = se pudo).
create function pg_temp.err(p_sql text) returns text language plpgsql as $f$
begin
  execute p_sql;
  return null;
exception when others then return sqlerrm;
end $f$;

do $$
declare
  SRV constant uuid := '00000000-0000-0000-0000-0000000000ff';
  u1 uuid := gen_random_uuid(); u2 uuid := gen_random_uuid(); u3 uuid := gen_random_uuid(); ux uuid := gen_random_uuid();
  uy uuid := gen_random_uuid(); uz uuid := gen_random_uuid(); uw uuid := gen_random_uuid(); uv uuid := gen_random_uuid(); ab6 uuid;
  w1 uuid := gen_random_uuid(); w2 uuid := gen_random_uuid(); w3 uuid := gen_random_uuid(); w4 uuid := gen_random_uuid();
  w5 uuid := gen_random_uuid(); w6 uuid := gen_random_uuid();
  o1 uuid := gen_random_uuid(); o2 uuid := gen_random_uuid(); o3 uuid := gen_random_uuid(); o4 uuid := gen_random_uuid();
  o5 uuid := gen_random_uuid(); o6 uuid := gen_random_uuid(); o7 uuid := gen_random_uuid(); o8 uuid := gen_random_uuid();
  g1 uuid; g2 uuid; g3 uuid; gx uuid; d1 uuid; d2 uuid; dv uuid; ab1 uuid; ab2 uuid; ab3 uuid; ab4 uuid; ab5 uuid; abx uuid;
  j jsonb; j2 jsonb; n integer; n2 integer; n3 integer; s text; s2 text; b boolean; d date; d0 date; hoy date; rec record;
  q1 bigint; q2 bigint; q3 bigint; f1 uuid; f2 uuid;
  p7o1 uuid := gen_random_uuid(); p7o2 uuid := gen_random_uuid(); p7o3 uuid := gen_random_uuid(); p7d uuid; p7g uuid; p7g2 uuid; p7dv uuid;   -- 007
  r8o1 uuid := gen_random_uuid(); r8o2 uuid := gen_random_uuid(); r8o3 uuid := gen_random_uuid(); r8d1 uuid; r8d2 uuid; r8d3 uuid; r8o4 uuid := gen_random_uuid(); r8d4 uuid;   -- 008
  v_ok integer; v_total integer; v_fallas text;
begin
  hoy := cobros_privado.hoy('America/Argentina/Buenos_Aires');
  insert into cobros.cuentas (codigo, nombre) values ('cuenta_a', 'Cuenta A de prueba'), ('cuenta_b', 'Cuenta B de prueba');
  insert into auth.users (id, email, aud, role, email_confirmed_at) values
    (u1, 'paq-u1@prueba.local', 'authenticated', 'authenticated', now()),
    (u2, 'paq-u2@prueba.local', 'authenticated', 'authenticated', now()),
    (u3, 'paq-u3@prueba.local', 'authenticated', 'authenticated', now()),
    (ux, 'paq-ux@prueba.local', 'authenticated', 'authenticated', now()),
    (uy, 'paq-uy@prueba.local', 'authenticated', 'authenticated', now()),
    (uz, 'paq-uz@prueba.local', 'authenticated', 'authenticated', now());
  insert into pg_temp.objetos (id, pagador, acepta_debito) values
    (o1, u1, false), (o2, u1, false), (o3, u1, true), (o4, u2, true), (o5, u1, false), (o6, u1, true), (o7, ux, true), (o8, u2, false);

  -- =================================================================== G: ganchos por defecto (sin efecto)
  -- Solo con los ganchos del paquete (en una base donde la app ya los reemplazó, salen: los prueba la copia de la base).
  if exists (select 1 from pg_proc p join pg_namespace s0 on s0.oid = p.pronamespace
             where s0.nspname = 'cobros_ganchos' and p.prosrc ~ '[a-z_]+\.[a-z_]+') then
    insert into res (num, estado, detalle) values ('G1', 'sale', 'ganchos de la app'), ('G2', 'sale', 'ganchos de la app'),
                                                  ('G3', 'sale', 'ganchos de la app');
  else
  j := cobros_privado.abrir_pago('cuenta_a', o8, u2, 'Objeto ocho', 500, 'ARS');
  j2 := cobros.aplicar_pago('cuenta_a', (j->>'id')::uuid, 'aprobado', 500, 'ARS', 'ORD-G1', 'MP-G1', now());
  perform pg_temp.chk('G1', j2->>'resultado' = 'aplicado'
    and (select estado = 'aprobado' and periodo_desde is null and periodo_hasta is null and aplicado_en is not null
         from cobros.pagos where id = (j->>'id')::uuid), 'al_aprobar por defecto: ' || j2::text);
  perform pg_temp.chk('G2', pg_temp.err(format('select cobros.registrar_debito(''cuenta_a'', %L, ''SUS-G2'', 100, ''activo'')', o3))
    like '%objeto_inexistente%', 'objeto_de_debito por defecto acepta débitos');
  j2 := cobros.aplicar_pago('cuenta_a', (j->>'id')::uuid, 'devuelto', 500, 'ARS', 'ORD-G1', 'MP-G1', now());
  perform pg_temp.chk('G3', j2->>'resultado' = 'aplicado' and (select estado from cobros.pagos where id = (j->>'id')::uuid) = 'devuelto',
    'al_cambiar por defecto: ' || j2::text);
  end if;

  -- ganchos de la app de prueba
  create or replace function cobros_ganchos.al_aprobar(p_pago cobros.pagos) returns jsonb
  language plpgsql security definer set search_path = '' as $g$
  declare v text;
  begin
    insert into pg_temp.llamadas (que, dato) values ('al_aprobar', jsonb_build_object('pago', p_pago.id, 'aprobado_en', p_pago.aprobado_en));
    select o.estado into v from pg_temp.objetos o where o.id = p_pago.objeto_id for update;
    if v = 'cerrado' then return jsonb_build_object('revisar', 'objeto_cerrado'); end if;
    update pg_temp.objetos set estado = 'abierto' where id = p_pago.objeto_id;
    return jsonb_build_object('desde', current_date, 'hasta', current_date + 29);
  end $g$;
  create or replace function cobros_ganchos.al_cambiar(p_pago cobros.pagos, p_estado text) returns void
  language plpgsql security definer set search_path = '' as $g$
  begin
    insert into pg_temp.llamadas (que, dato) values ('al_cambiar', jsonb_build_object('pago', p_pago.id, 'estado', p_estado, 'antes', p_pago.estado));
  end $g$;
  create or replace function cobros_ganchos.objeto_de_debito(p_cuenta text, p_objeto uuid) returns jsonb
  language plpgsql security definer set search_path = '' as $g$
  declare v uuid;
  begin
    select o.pagador into v from pg_temp.objetos o where o.id = p_objeto and o.acepta_debito;
    if v is null then return null; end if;
    return jsonb_build_object('pagador', v, 'concepto', 'Cuota de prueba');
  end $g$;
  create or replace function cobros_ganchos.cobro_huerfano(p_cuenta text, p_estado text, p_monto numeric,
    p_aprobado_en timestamptz, p_mp_pago_id text) returns void
  language plpgsql security definer set search_path = '' as $g$
  begin
    insert into pg_temp.llamadas (que, dato) values ('cobro_huerfano', jsonb_build_object('mp_pago_id', p_mp_pago_id, 'monto', p_monto));
  end $g$;
  create or replace function cobros_ganchos.devolucion_resuelta(p_devolucion cobros.devoluciones, p_estado text) returns void
  language plpgsql security definer set search_path = '' as $g$
  begin
    insert into pg_temp.llamadas (que, dato) values ('devolucion_resuelta', jsonb_build_object('devolucion', p_devolucion.id, 'estado', p_estado));
  end $g$;
  create or replace function cobros_ganchos.pedido_fallido(p_pedido cobros.pedidos_mp) returns void
  language plpgsql security definer set search_path = '' as $g$
  begin
    insert into pg_temp.llamadas (que, dato) values ('pedido_fallido', jsonb_build_object('pedido', p_pedido.id, 'estado', p_pedido.estado));
  end $g$;
  create or replace function cobros_ganchos.al_cambiar_abono(p_antes cobros.abonos, p_despues cobros.abonos) returns void
  language plpgsql security definer set search_path = '' as $g$
  begin
    insert into pg_temp.llamadas (que, dato) values ('al_cambiar_abono', jsonb_build_object('abono', p_despues.id,
      'antes', p_antes.pagado_hasta, 'despues', p_despues.pagado_hasta));
  end $g$;

  -- =================================================================== F: forma por objeto
  j := cobros_privado.abrir_pago('cuenta_a', o1, u1, 'Objeto uno', 1000, 'ARS'); g1 := (j->>'id')::uuid;
  perform pg_temp.chk('F1', (select estado = 'pendiente' and cuenta = 'cuenta_a' and objeto_id = o1 and pagador_id = u1 and monto = 1000
                             from cobros.pagos where id = g1), 'abrir_pago no creó el pago pendiente');
  j2 := cobros_privado.abrir_pago('cuenta_a', o1, u1, 'Objeto uno', 1000, 'ARS');
  perform pg_temp.chk('F2', (j2->>'id')::uuid = g1 and j2->>'reemplazado_mp_order_id' is null, 'no reusó el pago sin página: ' || j2::text);
  -- F-NAN: 'NaN' pasa "monto > 0" en Postgres; abrir_pago y la tabla lo frenan (también el cero y el vacío)
  perform pg_temp.chk('F-NAN', pg_temp.err(format('select cobros_privado.abrir_pago(''cuenta_a'', %L, %L, ''NaN'', ''NaN''::numeric)', gen_random_uuid(), u1)) like '%monto_invalido%'
    and pg_temp.err(format('select cobros_privado.abrir_pago(''cuenta_a'', %L, %L, ''Cero'', 0)', gen_random_uuid(), u1)) like '%monto_invalido%'
    and pg_temp.err(format('select cobros_privado.abrir_pago(''cuenta_a'', %L, %L, ''Vacío'', null)', gen_random_uuid(), u1)) like '%monto_invalido%'
    and pg_temp.err('insert into cobros.pagos (cuenta, concepto, monto) values (''cuenta_a'', ''NaN'', ''NaN'')') like '%pagos_monto_check%',
    'un pago con monto NaN, cero o vacío no se frenó');
  perform cobros.registrar_order(g1, 'ORD-1', 'https://pago.prueba/1', now() + interval '1 day');
  perform pg_temp.chk('F3', (select mp_order_id = 'ORD-1' and pagina_url = 'https://pago.prueba/1' from cobros.pagos where id = g1)
    and pg_temp.err(format('select cobros.registrar_order(%L, ''ORD-OTRA'', ''https://pago.prueba/x'', now())', g1)) like '%pago_inexistente%',
    'registrar_order');
  -- cuenta cruzada: un aviso de la cuenta B no aplica un pago de la A
  j := cobros.aplicar_pago('cuenta_b', g1, 'aprobado', 1000, 'ARS', 'ORD-1', 'MP-1', now());
  perform pg_temp.chk('F4', j->>'motivo' = 'cuenta_distinta' and (select estado from cobros.pagos where id = g1) = 'pendiente'
    and not exists (select 1 from pg_temp.llamadas), 'cuenta cruzada: ' || j::text);
  j := cobros.aplicar_pago('cuenta_a', g1, 'aprobado', 1000, 'ARS', 'ORD-1', 'MP-1', now() - interval '1 hour');
  perform pg_temp.chk('F5', j->>'resultado' = 'aplicado'
    and (select estado = 'aprobado' and periodo_desde = current_date and periodo_hasta = current_date + 29 and mp_pago_id = 'MP-1'
         and aplicado_en is not null from cobros.pagos where id = g1)
    and (select estado from pg_temp.objetos where id = o1) = 'abierto'
    and (select count(*) from pg_temp.llamadas where que = 'al_aprobar') = 1
    and (select (dato->>'aprobado_en')::timestamptz from pg_temp.llamadas where que = 'al_aprobar') = now() - interval '1 hour',
    'aprobar: ' || j::text);
  j := cobros.aplicar_pago('cuenta_a', g1, 'aprobado', 1000, 'ARS', 'ORD-1', 'MP-1', now());
  perform pg_temp.chk('F6', j->>'resultado' = 'repetido' and (select count(*) from pg_temp.llamadas where que = 'al_aprobar') = 1
    and (select count(*) from cobros.historial where pago_id = g1 and estado = 'aprobado') = 1, 'una sola vez: ' || j::text);
  -- monto distinto, otra operación, aprobado tardío y el gancho que pide revisar: quedan para revisar, con su revisión
  j := cobros_privado.abrir_pago('cuenta_a', o2, u1, 'Objeto dos', 2000, 'ARS'); g2 := (j->>'id')::uuid;
  j := cobros.aplicar_pago('cuenta_a', g2, 'aprobado', 1999, 'ARS', 'ORD-2', 'MP-2', now());
  perform pg_temp.chk('F7', j->>'resultado' = 'para_revisar' and j->>'motivo' = 'monto_distinto'
    and (select para_revisar and revisar_motivo = 'monto_distinto' and estado = 'aprobado' from cobros.pagos where id = g2)
    and exists (select 1 from cobros.revisiones where pago_id = g2 and motivo = 'monto_distinto' and monto = 1999)
    and (select count(*) from pg_temp.llamadas where que = 'al_aprobar') = 1, 'monto distinto: ' || j::text);
  j := cobros_privado.abrir_pago('cuenta_a', o5, u1, 'Objeto cinco', 500, 'ARS'); g3 := (j->>'id')::uuid;
  perform cobros.registrar_order(g3, 'ORD-5', 'https://pago.prueba/5', now() + interval '1 day');
  j := cobros.aplicar_pago('cuenta_a', g3, 'aprobado', 500, 'ARS', 'ORD-5-OTRA', 'MP-5', now());
  perform pg_temp.chk('F8', j->>'motivo' = 'otra_operacion' and exists (select 1 from cobros.revisiones where pago_id = g3 and motivo = 'otra_operacion'),
    'otra operación: ' || j::text);
  j := cobros_privado.abrir_pago('cuenta_a', o6, u1, 'Objeto seis', 700, 'ARS'); gx := (j->>'id')::uuid;
  j := cobros.aplicar_pago('cuenta_a', gx, 'vencido', 700, 'ARS', null, null, now());
  j2 := cobros.aplicar_pago('cuenta_a', gx, 'aprobado', 700, 'ARS', 'ORD-6', 'MP-6', now());
  perform pg_temp.chk('F9', j->>'resultado' = 'anotado' and j2->>'motivo' = 'aprobado_tardio'
    and (select para_revisar from cobros.pagos where id = gx), 'aprobado tardío: ' || j2::text);
  update pg_temp.objetos set estado = 'cerrado' where id = o3;
  j := cobros_privado.abrir_pago('cuenta_a', o3, u1, 'Objeto tres', 300, 'ARS'); gx := (j->>'id')::uuid;
  j := cobros.aplicar_pago('cuenta_a', gx, 'aprobado', 300, 'ARS', 'ORD-3', 'MP-3', now());
  perform pg_temp.chk('F10', j->>'motivo' = 'objeto_cerrado' and (select para_revisar and revisar_motivo = 'objeto_cerrado' and periodo_desde is null
    from cobros.pagos where id = gx) and exists (select 1 from cobros.revisiones where pago_id = gx), 'el gancho pidió revisar: ' || j::text);
  update pg_temp.objetos set estado = 'libre' where id = o3;
  j := cobros.aplicar_pago('cuenta_a', gen_random_uuid(), 'aprobado', 1, 'ARS', 'ORD-X', 'MP-X', now());
  perform pg_temp.chk('F11', j->>'resultado' = 'pago_inexistente'
    and exists (select 1 from cobros.historial where resultado = 'pago_inexistente' and detalle->>'mp_pago_id' = 'MP-X'), 'pago inexistente');
  -- rechazo, devolución y vencido
  j := cobros_privado.abrir_pago('cuenta_a', o2, u1, 'Objeto dos', 2000, 'ARS'); gx := (j->>'id')::uuid;
  j := cobros.aplicar_pago('cuenta_a', gx, 'rechazado', 2000, 'ARS', 'ORD-2B', null, now());
  perform pg_temp.chk('F12', j->>'resultado' = 'anotado' and (select estado from cobros.pagos where id = gx) = 'rechazado'
    and exists (select 1 from pg_temp.llamadas where que = 'al_cambiar' and dato->>'estado' = 'rechazado' and dato->>'pago' = gx::text),
    'rechazo: ' || j::text);
  j := cobros.aplicar_pago('cuenta_a', g1, 'devuelto', 1000, 'ARS', 'ORD-1', 'MP-1', now());
  perform pg_temp.chk('F13', (select estado from cobros.pagos where id = g1) = 'devuelto'
    and exists (select 1 from pg_temp.llamadas where que = 'al_cambiar' and dato->>'estado' = 'devuelto' and dato->>'antes' = 'aprobado'),
    'devuelto: el gancho no recibió la fila de antes');
  j := cobros_privado.abrir_pago('cuenta_a', o8, u2, 'Objeto ocho', 900, 'ARS'); gx := (j->>'id')::uuid;
  j := cobros.aplicar_pago('cuenta_a', gx, 'vencido', 900, 'ARS', null, null, now());
  perform pg_temp.chk('F14', j->>'resultado' = 'anotado' and (select estado from cobros.pagos where id = gx) = 'vencido', 'vencido');
  perform pg_temp.chk('F15', pg_temp.err('select cobros.aplicar_pago(''cuenta_a'', null, ''raro'', 1, ''ARS'')') like '%estado_invalido%'
    and pg_temp.err('select cobros.aplicar_pago(''no_existe'', null, ''aprobado'', 1, ''ARS'')') like '%cuenta_invalida%', 'validaciones');
  -- página vieja: se reemplaza y se devuelve su order; vencer_paginas
  j := cobros_privado.abrir_pago('cuenta_a', o4, u2, 'Objeto cuatro', 400, 'ARS'); gx := (j->>'id')::uuid;
  perform cobros.registrar_order(gx, 'ORD-4', 'https://pago.prueba/4', now() + interval '1 hour');
  j2 := cobros_privado.abrir_pago('cuenta_a', o4, u2, 'Objeto cuatro', 400, 'ARS');
  perform pg_temp.chk('F16', j2->>'reemplazado_mp_order_id' = 'ORD-4' and (select estado from cobros.pagos where id = gx) = 'vencido',
    'reemplazo de página: ' || j2::text);
  update cobros.pagos set pagina_vence_en = now() - interval '1 minute', pagina_url = 'https://pago.prueba/4b' where id = (j2->>'id')::uuid;
  n := cobros_privado.vencer_paginas();
  perform pg_temp.chk('F17', n >= 1 and (select estado from cobros.pagos where id = (j2->>'id')::uuid) = 'vencido', 'vencer_paginas: ' || n);

  -- =================================================================== débito automático
  d1 := cobros.registrar_debito('cuenta_a', o3, 'SUS-1', 1500, 'activo');
  perform pg_temp.chk('F18', (select cuenta = 'cuenta_a' and objeto_id = o3 and pagador_id = u1 and concepto = 'Cuota de prueba'
    and moneda = 'ARS' and estado = 'activo' from cobros.debitos where id = d1), 'alta del débito');
  perform pg_temp.chk('F19', pg_temp.err(format('select cobros.registrar_debito(''cuenta_a'', %L, ''SUS-NO'', 100, ''activo'')', o1))
    like '%objeto_inexistente%', 'un objeto que no acepta débito dio de alta uno');
  perform pg_temp.chk('F20', pg_temp.err(format('select cobros.registrar_debito(''cuenta_b'', %L, ''SUS-1'', 9, ''cancelado'')', o3))
    like '%cuenta_distinta%' and (select estado = 'activo' and monto = 1500 from cobros.debitos where id = d1),
    'otra cuenta cambió el débito');
  b := cobros.registrar_debito('cuenta_a', o3, 'SUS-1', 1600, 'pausado') = d1;
  perform pg_temp.chk('F21', b
    and (select estado = 'pausado' and monto = 1600 from cobros.debitos where id = d1), 'cambio de estado del débito');
  perform cobros.registrar_debito('cuenta_a', o3, 'SUS-1', 1500, 'activo');
  j := cobros.aplicar_pago('cuenta_a', null, 'rechazado', 1500, 'ARS', null, 'MP-C1', now(), 'SUS-1');
  perform pg_temp.chk('F22', j->>'resultado' = 'anotado' and (select primer_rechazo_en is not null from cobros.debitos where id = d1)
    and (select forma = 'debito' and objeto_id = o3 and pagador_id = u1 and concepto = 'Cuota de prueba' and estado = 'rechazado'
         from cobros.pagos where mp_pago_id = 'MP-C1'), 'cuota rechazada: ' || j::text);
  j := cobros.aplicar_pago('cuenta_a', null, 'aprobado', 1500, 'ARS', null, 'MP-C2', now(), 'SUS-1');
  j2 := cobros.aplicar_pago('cuenta_a', null, 'aprobado', 1500, 'ARS', null, 'MP-C2', now(), 'SUS-1');
  perform pg_temp.chk('F23', j->>'resultado' = 'aplicado' and j2->>'resultado' = 'repetido'
    and (select primer_rechazo_en is null from cobros.debitos where id = d1)
    and (select count(*) from cobros.pagos where mp_pago_id = 'MP-C2') = 1, 'cuota aprobada: ' || j::text || ' / ' || j2::text);
  -- M1: una cuota de la cuenta B con una suscripción de la A no escribe nada en la A
  select count(*) into n from cobros.pagos;
  j := cobros.aplicar_pago('cuenta_b', null, 'aprobado', 1500, 'ARS', null, 'MP-C3', now(), 'SUS-1');
  perform pg_temp.chk('F24', j->>'motivo' = 'cuenta_distinta' and (select count(*) from cobros.pagos) = n, 'cuota cruzada: ' || j::text);
  -- débito inexistente: rastro y un solo llamado al gancho por cobro aprobado (un rechazo no llama)
  j := cobros.aplicar_pago('cuenta_a', null, 'aprobado', 77, 'ARS', null, 'MP-H1', now() - interval '1 hour', 'SUS-NADA');
  j := cobros.aplicar_pago('cuenta_a', null, 'aprobado', 77, 'ARS', null, 'MP-H1', now() - interval '1 hour', 'SUS-NADA');
  j2 := cobros.aplicar_pago('cuenta_a', null, 'rechazado', 78, 'ARS', null, 'MP-H2', now(), 'SUS-NADA');
  perform pg_temp.chk('F25', j->>'resultado' = 'debito_inexistente' and j2->>'resultado' = 'debito_inexistente'
    and (select count(*) from pg_temp.llamadas where que = 'cobro_huerfano') = 1
    and (select count(*) from cobros.historial where resultado = 'debito_inexistente' and detalle->>'mp_pago_id' = 'MP-H1') = 2,
    'débito inexistente');
  -- débito sin objeto (el objeto se borró): rastro, gancho una vez y la baja pedida una vez
  d2 := cobros.registrar_debito('cuenta_a', o4, 'SUS-2', 800, 'activo');
  update cobros.debitos set objeto_id = null where id = d2;
  j := cobros.aplicar_pago('cuenta_a', null, 'aprobado', 800, 'ARS', null, 'MP-H3', now(), 'SUS-2');
  j2 := cobros.aplicar_pago('cuenta_a', null, 'aprobado', 800, 'ARS', null, 'MP-H3', now(), 'SUS-2');
  perform pg_temp.chk('F26', j->>'resultado' = 'debito_sin_objeto' and j2->>'resultado' = 'debito_sin_objeto'
    and (select count(*) from pg_temp.llamadas where que = 'cobro_huerfano') = 2
    and (select count(*) from cobros.pedidos_mp where debito_id = d2 and tipo = 'cancelar' and motivo = 'sin_objeto') = 1
    and (select cuenta from cobros.pedidos_mp where debito_id = d2) = 'cuenta_a', 'débito sin objeto');
  b := cobros.registrar_debito('cuenta_a', null, 'SUS-2', 800, 'cancelado') = d2;
  perform pg_temp.chk('F27', b
    and (select estado = 'cancelado' and baja_en is not null from cobros.debitos where id = d2), 'baja de un débito sin objeto');

  -- =================================================================== cola de pedidos
  n := cobros_privado.pedir_mp('pausar', 'prueba', array[d1]);
  select max(id) into q1 from cobros.pedidos_mp where debito_id = d1;
  n2 := cobros_privado.pedir_mp('reanudar', 'prueba', array[d1]);
  select max(id) into q2 from cobros.pedidos_mp where debito_id = d1;
  perform pg_temp.chk('F28', n = 1 and n2 = 1 and (select estado from cobros.pedidos_mp where id = q1) = 'reemplazado'
    and (select estado = 'pendiente' and cuenta = 'cuenta_a' from cobros.pedidos_mp where id = q2) and cobros_privado.hay_pedidos_pendientes(),
    'reemplazo de pausar por reanudar');
  perform cobros_privado.pedir_mp('cambiar_monto', 'prueba', array[d1], 1700);
  select count(*), min(x.id) into n, q3 from cobros.pedidos_pendientes(200) x where x.debito_id = d1;
  perform pg_temp.chk('F29', n = 1 and q3 = q2, 'la cola entregó más de uno por débito o no el más viejo');
  perform cobros.confirmar_pedido(q2, true);
  perform pg_temp.chk('F30', (select estado from cobros.pedidos_mp where id = q2) = 'hecho'
    and pg_temp.err(format('select cobros.confirmar_pedido(%s, true)', q1)) like '%pedido_inexistente%', 'confirmar');
  select min(x.id) into q3 from cobros.pedidos_pendientes(200) x where x.debito_id = d1;
  for n in 1..10 loop perform cobros.confirmar_pedido(q3, false, 'no respondió'); end loop;
  perform pg_temp.chk('F31', (select estado = 'fallido' and intentos = 10 from cobros.pedidos_mp where id = q3)
    and (select count(*) from pg_temp.llamadas where que = 'pedido_fallido' and (dato->>'pedido')::bigint = q3) = 1, 'fallido a los 10');
  n := cobros_privado.pedir_mp('cancelar', 'prueba', array[d1]);
  n2 := cobros_privado.pedir_mp('pausar', 'prueba', array[d1]);
  perform pg_temp.chk('F32', n = 1 and n2 = 0, 'después de cancelar se pidió algo más');

  -- =================================================================== devoluciones
  dv := cobros_privado.pedir_devolucion(g2, 1999, 'pedido_de_prueba', u1);
  perform pg_temp.chk('F33', (select cuenta = 'cuenta_a' and objeto_id = o2 and pagador_id = u1 and estado = 'pedida' and pedida_por = u1
    from cobros.devoluciones where id = dv), 'pedir devolución');
  perform pg_temp.chk('F34', pg_temp.err(format('select cobros_privado.pedir_devolucion(%L, 1, ''otro'', null)', g2)) like '%ya_pedida%',
    'dos devoluciones abiertas del mismo pago');
  perform cobros.registrar_devolucion(dv, 'fallo_saldo');
  perform pg_temp.chk('F35', (select estado from cobros.devoluciones where id = dv) = 'fallo_saldo'
    and (select estado from cobros.pagos where id = g2) = 'aprobado'
    and exists (select 1 from pg_temp.llamadas where que = 'devolucion_resuelta' and dato->>'estado' = 'fallo_saldo'), 'falta de saldo');
  perform cobros.registrar_devolucion(dv, 'manual');
  perform pg_temp.chk('F36', (select estado = 'manual' and hecha_en is not null from cobros.devoluciones where id = dv)
    and (select estado from cobros.pagos where id = g2) = 'devuelto'
    and exists (select 1 from pg_temp.llamadas where que = 'devolucion_resuelta' and dato->>'estado' = 'manual')
    and pg_temp.err(format('select cobros.registrar_devolucion(%L, ''hecha'')', dv)) like '%devolucion_inexistente%', 'devolución manual');
  -- una abierta por pago también sin objeto
  update cobros.pagos set objeto_id = null where id = g3;
  dv := cobros_privado.pedir_devolucion(g3, 500, 'pedido_de_prueba', null);
  perform pg_temp.chk('F37', pg_temp.err(format('select cobros_privado.pedir_devolucion(%L, 500, ''otro'', null)', g3)) like '%ya_pedida%',
    'dos devoluciones abiertas de un pago sin objeto');

  -- =================================================================== candado y error del medio
  f1 := cobros.tomar_candado('cola', 30); f2 := cobros.tomar_candado('cola', 30);
  perform pg_temp.chk('F38', f1 is not null and f2 is null and not cobros.soltar_candado('cola', gen_random_uuid())
    and cobros.soltar_candado('cola', f1) and cobros.tomar_candado('cola', 30) is not null
    and pg_temp.err('select cobros.tomar_candado(''cola'', 0)') like '%segundos_invalidos%', 'candado');
  s := cobros.registrar_error('cuenta_a', 'consulta', 'ORD-E', '404'); s2 := cobros.registrar_error('cuenta_a', 'consulta', 'ORD-E', '404');
  perform pg_temp.chk('F39', s = 'anotado' and s2 = 'repetido' and cobros.registrar_error('cuenta_b', 'consulta', 'ORD-E', '404') = 'anotado',
    'error del medio: ' || s || '/' || s2);

  -- =================================================================== abonos (cuota por período)
  insert into cobros.planes (cuenta, codigo, nombre, precio, rige_desde, duracion, duracion_en, ventana_dias, gracia_dias, gracia_habiles, prueba_dias)
  values ('cuenta_a', 'mensual', 'Plan de 30 días', 1000, hoy - 400, 30, 'dias', 7, 5, true, 0),
         ('cuenta_b', 'mes', 'Plan de un mes', 2000, hoy - 400, 1, 'meses', 7, 5, false, 14);
  -- cálculos puros con fechas fijas (jueves 05/11/2026: vence el viernes 06; 5 hábiles = viernes 13)
  select k.estado, k.vence, k.corte into rec from cobros.calcular_corte(date '2026-11-05', false, null, date '2026-11-12', false, false, 5, true) k;
  perform pg_temp.chk('A1', rec.vence = date '2026-11-06' and rec.corte = date '2026-11-13' and rec.estado = 'vencido'
    and (select estado from cobros.calcular_corte(date '2026-11-05', false, null, date '2026-11-13', false, false, 5, true)) = 'cortado'
    and (select estado from cobros.calcular_corte(date '2026-11-05', false, null, date '2026-11-05', false, false, 5, true)) = 'al_dia',
    'corte con días hábiles: ' || rec::text);
  perform pg_temp.chk('A2', (select corte from cobros.calcular_corte(date '2026-11-05', false, null, date '2026-11-10', false, false, 5, false)) = date '2026-11-11'
    and (select estado from cobros.calcular_corte(date '2026-11-05', false, null, date '2026-11-10', false, false, 5, false)) = 'vencido'
    and (select estado from cobros.calcular_corte(date '2026-11-05', false, null, date '2026-11-11', false, false, 5, false)) = 'cortado',
    'corte con días corridos');
  perform pg_temp.chk('A3', (select corte from cobros.calcular_corte(date '2026-11-05', false, null, date '2026-11-06', true, false, 5, true)) = date '2026-11-06'
    and (select corte from cobros.calcular_corte(date '2026-11-05', false, null, date '2026-11-06', false, true, 5, true)) = date '2026-11-06'
    and (select corte from cobros.calcular_corte(date '2026-11-05', false, null, date '2026-11-06', false, false, 0, true)) = date '2026-11-06',
    'baja, prueba o sin gracia: el corte no es el día del vencimiento');
  perform pg_temp.chk('A4', (select estado = 'cortesia' and corte is null from cobros.calcular_corte(date '2026-01-01', true, null, date '2026-11-06', false, false, 5, true))
    and (select estado from cobros.calcular_corte(date '2026-01-01', true, date '2026-02-01', date '2026-11-06', false, false, 5, true)) = 'cortado',
    'cortesía');
  perform pg_temp.chk('A5', (select pagado_hasta = date '2026-11-23' and prueba from cobros.calcular_prueba(date '2026-11-10', 14))
    and (select pagado_hasta from cobros.calcular_prueba(date '2026-11-10', 0)) = date '2026-11-09'
    and (select pagado_hasta from cobros.calcular_prueba(date '2026-11-10', 100)) = date '2027-01-08',
    'prueba gratis');
  perform pg_temp.chk('A6', cobros_privado.periodo_hasta(date '2026-01-15', 1, 'meses') = date '2026-02-14'
    and cobros_privado.periodo_hasta(date '2026-01-31', 1, 'meses') = date '2026-02-27'
    and cobros_privado.periodo_hasta(date '2026-01-01', 30, 'dias') = date '2026-01-30'
    and cobros_privado.primer_vencimiento_cortesia(date '2026-11-20', 5) = date '2026-12-05', 'períodos y salida de la cortesía');
  -- alta de abonos
  ab1 := cobros_privado.crear_abono('cuenta_a', 'mensual', u1);
  ab2 := cobros_privado.crear_abono('cuenta_b', 'mes', u1);
  perform pg_temp.chk('A7', (select pagado_hasta = hoy - 1 and prueba from cobros.abonos where id = ab1)
    and (select pagado_hasta = hoy + 13 and prueba from cobros.abonos where id = ab2), 'alta con y sin prueba');
  perform pg_temp.chk('A8', pg_temp.err(format('select cobros_privado.crear_abono(''cuenta_a'', ''mensual'', %L)', u1)) like '%ya_tiene_abono%'
    and pg_temp.err(format('select cobros_privado.crear_abono(''cuenta_a'', ''no_hay'', %L)', u2)) like '%sin_plan%', 'alta repetida o sin plan');
  -- estado: el propio con sesión; el de otro, nada; el servidor, el que pida; sin sesión, nada
  perform pg_temp.como(u1); select count(*), min(x.estado) into n, s from cobros.estado_de_mi_abono('cuenta_a') x; execute 'reset role';
  perform pg_temp.como(u2); select count(*) into n2 from cobros.estado_de_mi_abono('cuenta_a', u1); execute 'reset role';
  perform pg_temp.como(SRV); select count(*) into n3 from cobros.estado_de_mi_abono('cuenta_a', u1); execute 'reset role';
  perform pg_temp.chk('A9', n = 1 and s = 'cortado' and n2 = 0 and n3 = 1, 'estado del abono: propio=' || n || ' ' || coalesce(s, '')
    || ' ajeno=' || n2 || ' servidor=' || n3);
  perform pg_temp.p('A10', null, 'select * from cobros.estado_de_mi_abono(''cuenta_a'')', '42501');
  -- S1: con el pase de una sesión que ya se cerró (o que nunca existió), el abono propio tampoco se lee
  perform pg_temp.como(u1, gen_random_uuid());
  begin
    perform count(*) from cobros.estado_de_mi_abono('cuenta_a');
    s := 'se leyó';
  exception when others then s := sqlerrm;
  end;
  execute 'reset role';
  perform pg_temp.chk('S1', s = 'sin_sesion', 'con la sesión cerrada: ' || coalesce(s, ''));
  -- cobrar: abre el cobro con el precio vigente; lo reusa; todavía no; cortesía
  select * into rec from cobros.abrir_pago_de_abono(ab1);
  gx := rec.pago_id;
  perform pg_temp.chk('A11', not rec.reusado and rec.monto = 1000 and rec.horas_pagina = 24
    and (select abono_id = ab1 and plan_codigo = 'mensual' and concepto = 'Plan de 30 días' and pagador_id = u1 and objeto_id is null
         from cobros.pagos where id = gx), 'abrir el cobro del abono');
  perform pg_temp.chk('A12', (select pago_id = gx and reusado from cobros.abrir_pago_de_abono(ab1)), 'no reusó el cobro');
  perform pg_temp.chk('A13', pg_temp.err(format('select * from cobros.abrir_pago_de_abono(%L)', ab2)) like '%todavia_no%', 'cobró antes de la ventana');
  -- acreditar: el período empieza el día de la aprobación si ya venció; termina la prueba; no llama al gancho de objetos
  select count(*) into n from pg_temp.llamadas where que = 'al_aprobar';
  j := cobros.aplicar_pago('cuenta_a', gx, 'aprobado', 1000, 'ARS', 'ORD-A1', 'MP-A1', now());
  perform pg_temp.chk('A14', j->>'resultado' = 'aplicado'
    and (select pagado_hasta = hoy + 29 and not prueba from cobros.abonos where id = ab1)
    and (select periodo_desde = hoy and periodo_hasta = hoy + 29 from cobros.pagos where id = gx)
    and (select count(*) from pg_temp.llamadas where que = 'al_aprobar') = n
    and exists (select 1 from pg_temp.llamadas where que = 'al_cambiar_abono' and dato->>'abono' = ab1::text),
    'acreditar el abono: ' || j::text);
  -- al día y dentro de la ventana: el período nuevo empieza en el vencimiento
  update cobros.abonos set pagado_hasta = hoy + 3 where id = ab1;
  select * into rec from cobros.abrir_pago_de_abono(ab1);
  j := cobros.aplicar_pago('cuenta_a', rec.pago_id, 'aprobado', 1000, 'ARS', 'ORD-A2', 'MP-A2', now());
  perform pg_temp.chk('A15', (select pagado_hasta from cobros.abonos where id = ab1) = hoy + 3 + 30
    and (select periodo_desde from cobros.pagos where id = rec.pago_id) = hoy + 4, 'pago adelantado: ' || j::text);
  g1 := rec.pago_id;
  -- aprobación con fecha: nunca antes de armar el cobro
  update cobros.abonos set pagado_hasta = hoy - 20 where id = ab1;
  select * into rec from cobros.abrir_pago_de_abono(ab1);
  update cobros.pagos set creado_en = now() - interval '3 days' where id = rec.pago_id;
  j := cobros.aplicar_pago('cuenta_a', rec.pago_id, 'aprobado', 1000, 'ARS', 'ORD-A3', 'MP-A3', now() - interval '10 days');
  perform pg_temp.chk('A16', (select periodo_desde from cobros.pagos where id = rec.pago_id)
      = ((now() - interval '3 days') at time zone 'America/Argentina/Buenos_Aires')::date,
    'aprobado con fecha anterior al cobro: ' || j::text);
  g2 := rec.pago_id;
  -- devolución por aviso: se restan los días que quedan de ese pago y los que venían después se corren
  select pagado_hasta into d0 from cobros.abonos where id = ab1;
  update cobros.abonos set pagado_hasta = hoy + 40 where id = ab1;
  update cobros.pagos set periodo_desde = hoy + 11, periodo_hasta = hoy + 40 where id = g2;
  update cobros.pagos set periodo_desde = hoy - 19, periodo_hasta = hoy + 10 where id = g1;
  j := cobros.aplicar_pago('cuenta_a', g1, 'devuelto', 1000, 'ARS', 'ORD-A2', 'MP-A2', now());
  perform pg_temp.chk('A17', (select pagado_hasta from cobros.abonos where id = ab1) = hoy + 40 - 11
    and (select periodo_desde = hoy and periodo_hasta = hoy + 29 from cobros.pagos where id = g2)
    and (select estado from cobros.pagos where id = g1) = 'devuelto'
    and not exists (select 1 from pg_temp.llamadas where que = 'al_cambiar' and dato->>'pago' = g1::text),
    'devolución de un pago del abono: ' || j::text);
  -- devolución por la API: misma regla (M4)
  dv := cobros_privado.pedir_devolucion(g2, 1000, 'pedido_de_prueba', u1);
  perform cobros.registrar_devolucion(dv, 'hecha', 'MP-DEV-A');
  perform pg_temp.chk('A18', (select pagado_hasta from cobros.abonos where id = ab1) = hoy - 1
    and (select estado from cobros.pagos where id = g2) = 'devuelto', 'devolución por la API no restó los días del abono');
  -- reemplazo de una página con order a punto de vencer, con la consulta previa
  update cobros.abonos set pagado_hasta = hoy - 1 where id = ab1;
  select * into rec from cobros.abrir_pago_de_abono(ab1); gx := rec.pago_id;
  perform cobros.registrar_order(gx, 'ORD-A4', 'https://pago.prueba/a4', now() + interval '1 hour');
  select count(*) into n from cobros.pendiente_a_reemplazar(ab1) x where x.mp_order_id = 'ORD-A4';
  update cobros.pagos set creado_en = now() - interval '1 minute' where id = gx;   -- en la transacción, now() no avanza
  select * into rec from cobros.abrir_pago_de_abono(ab1);
  perform pg_temp.chk('A19', n = 1 and rec.reemplazado_mp_order_id = 'ORD-A4' and rec.pago_id <> gx
    and (select estado from cobros.pagos where id = gx) = 'vencido', 'reemplazo de la página del abono');
  -- el reemplazado, si igual se aprueba, queda para revisar con su motivo; revisiones: reclamar, confirmar, soltar
  j := cobros.aplicar_pago('cuenta_a', gx, 'aprobado', 1000, 'ARS', 'ORD-A4', 'MP-A4', now());
  perform pg_temp.chk('A20', j->>'motivo' = 'reemplazado' and exists (select 1 from cobros.revisiones where pago_id = gx and motivo = 'reemplazado'),
    'aprobado de un cobro reemplazado: ' || j::text);
  select count(*) into n from cobros.reclamar_revisiones(100) x where x.pago_id = gx;
  select count(*) into n2 from cobros.reclamar_revisiones(100) x where x.pago_id = gx;
  update cobros.revisiones set reclamada_en = now() - interval '16 minutes' where pago_id = gx;
  select count(*) into n3 from cobros.reclamar_revisiones(100) x where x.pago_id = gx;
  perform pg_temp.chk('A21', n = 1 and n2 = 0 and n3 = 1, 'reclamar revisiones: ' || n || '/' || n2 || '/' || n3);
  perform cobros.soltar_revision((select id from cobros.revisiones where pago_id = gx));
  select count(*) into n from cobros.reclamar_revisiones(100) x where x.pago_id = gx;
  perform cobros.confirmar_revision((select id from cobros.revisiones where pago_id = gx));
  update cobros.revisiones set reclamada_en = null where pago_id = gx;
  select count(*) into n2 from cobros.reclamar_revisiones(100) x where x.pago_id = gx;
  perform pg_temp.chk('A22', n = 1 and n2 = 0 and (select avisada_en is not null from cobros.revisiones where pago_id = gx),
    'soltar y confirmar revisiones');
  -- un solo cobro puntual pendiente por abono
  perform pg_temp.chk('A23', pg_temp.err(format('insert into cobros.pagos (cuenta, abono_id, concepto, monto) values (''cuenta_a'', %L, ''x'', 1)', ab1))
    like '%pagos_un_pendiente_por_abono%', 'dos cobros pendientes en un abono');
  -- precio nuevo: los pendientes con el precio viejo se listan y se vencen
  perform cobros.registrar_order(rec.pago_id, 'ORD-A5', 'https://pago.prueba/a5', now() + interval '1 day');
  insert into cobros.planes (cuenta, codigo, nombre, precio, rige_desde) values ('cuenta_a', 'mensual', 'Plan de 30 días', 1200, hoy);
  select count(*) into n from cobros.pendientes_con_otro_precio('cuenta_a', 'mensual') x where x.pago_id = rec.pago_id;
  b := cobros.vencer_pendiente_otro_precio(rec.pago_id);
  b := b and not cobros.vencer_pendiente_otro_precio(rec.pago_id);
  select x.monto into n2 from cobros.abrir_pago_de_abono(ab1) x;
  perform pg_temp.chk('A24', n = 1 and b and (select estado from cobros.pagos where id = rec.pago_id) = 'vencido' and n2 = 1200,
    'precio viejo: ' || n || ' ' || b || ' ' || n2);
  -- baja sin renovación: solo al día; idempotente; se anula con un pago creado después
  perform pg_temp.chk('A25', pg_temp.err(format('select * from cobros_privado.pedir_baja(%L)', ab1)) like '%no_al_dia%', 'baja sin estar al día');
  update cobros.abonos set pagado_hasta = hoy + 2 where id = ab1;
  b := (select not ya from cobros_privado.pedir_baja(ab1)) and (select ya from cobros_privado.pedir_baja(ab1));
  perform pg_temp.como(SRV); select x.estado || '/' || x.baja_pedida || '/' || x.corte into s from cobros.estado_de_mi_abono('cuenta_a', u1) x;
  execute 'reset role';
  perform pg_temp.chk('A26', b and s = 'al_dia/true/' || (hoy + 3)
    and (select corte from cobros.calcular_corte(hoy + 2, false, null, hoy, true, false, 5, true)) = hoy + 3, 'baja');
  update cobros.abonos set baja_pedida_en = now() - interval '1 minute' where id = ab1;
  update cobros.pagos set creado_en = now() - interval '2 minutes' where abono_id = ab1 and estado = 'pendiente';
  select x.id into gx from cobros.pagos x where x.abono_id = ab1 and x.estado = 'pendiente';
  j := cobros.aplicar_pago('cuenta_a', gx, 'aprobado', 1200, 'ARS', 'ORD-A6', 'MP-A6', now());
  perform pg_temp.chk('A27', j->>'resultado' = 'aplicado' and (select baja_pedida_en is not null from cobros.abonos where id = ab1),
    'un pago de antes de la baja la anuló: ' || j::text || ' ' || coalesce((select baja_pedida_en::text from cobros.abonos where id = ab1), 'sin baja'));
  update cobros.abonos set pagado_hasta = hoy + 2 where id = ab1;
  select * into rec from cobros.abrir_pago_de_abono(ab1);
  j := cobros.aplicar_pago('cuenta_a', rec.pago_id, 'aprobado', 1200, 'ARS', 'ORD-A7', 'MP-A7', now());
  perform pg_temp.chk('A28', (select baja_pedida_en is null from cobros.abonos where id = ab1), 'un pago de después de la baja no la anuló');
  -- cortesía: con fecha, la primera cuota vence el día 5 del mes siguiente; acortarla devuelve los días; sin fecha, el propio
  ab3 := cobros_privado.crear_abono('cuenta_a', 'mensual', u2);
  perform cobros_privado.poner_cortesia(ab3, hoy + 60);
  d := cobros_privado.primer_vencimiento_cortesia(hoy + 61, 5) - 1;
  perform pg_temp.chk('A29', (select pagado_hasta = d and pagado_propio = hoy - 1 and not prueba from cobros.abonos where id = ab3)
    and pg_temp.err(format('select * from cobros.abrir_pago_de_abono(%L)', ab3)) like '%cortesia%'
    and pg_temp.err(format('select * from cobros_privado.pedir_baja(%L)', ab3)) like '%cortesia%', 'cortesía con fecha');
  perform cobros_privado.poner_cortesia(ab3, hoy + 10);
  perform pg_temp.chk('A30', (select pagado_hasta from cobros.abonos where id = ab3) = cobros_privado.primer_vencimiento_cortesia(hoy + 11, 5) - 1,
    'acortar la cortesía no devolvió los días');
  perform cobros_privado.poner_cortesia(ab3, null);
  perform pg_temp.como(SRV); select x.estado into s from cobros.estado_de_mi_abono('cuenta_a', u2) x; execute 'reset role';
  perform pg_temp.chk('A31', (select pagado_hasta = hoy - 1 and pagado_propio is null from cobros.abonos where id = ab3) and s = 'cortesia',
    'cortesía sin fecha: ' || coalesce(s, 'nulo'));
  perform cobros_privado.quitar_cortesia(ab3);
  perform pg_temp.chk('A32', (select pagado_hasta from cobros.abonos where id = ab3) = cobros_privado.primer_vencimiento_cortesia(hoy, 5) - 1
    and cobros.completar_base_cortesia() >= 0, 'salir de la cortesía');
  -- registro de cambios
  perform pg_temp.chk('A33', (select count(*) from cobros.cambios where tabla = 'abonos' and fila_id = ab3) >= 4
    and exists (select 1 from cobros.cambios where tabla = 'abonos' and fila_id = ab3 and que = 'update'
                and (antes->>'cortesia')::boolean is false and (despues->>'cortesia')::boolean)
    and (select count(*) from cobros.cambios where tabla = 'planes') = 3, 'registro de cambios');
  -- débito de un abono: la cuota se suma al abono y nunca es huérfana
  ab4 := cobros_privado.crear_abono('cuenta_b', 'mes', u2);
  d1 := cobros.registrar_debito_de_abono('cuenta_b', ab4, 'SUS-AB', 2000, 'activo');
  perform pg_temp.chk('A34', (select abono_id = ab4 and objeto_id is null and pagador_id = u2 and concepto = 'Plan de un mes' from cobros.debitos where id = d1)
    and pg_temp.err(format('select cobros.registrar_debito_de_abono(''cuenta_a'', %L, ''SUS-AB2'', 1, ''activo'')', ab4)) like '%abono_inexistente%',
    'alta del débito del abono');
  select pagado_hasta into d0 from cobros.abonos where id = ab4;
  select count(*) into n from pg_temp.llamadas where que = 'cobro_huerfano';
  j := cobros.aplicar_pago('cuenta_b', null, 'aprobado', 2000, 'ARS', null, 'MP-AB1', now(), 'SUS-AB');
  perform pg_temp.chk('A35', j->>'resultado' = 'aplicado' and (select pagado_hasta from cobros.abonos where id = ab4) = cobros_privado.periodo_hasta(d0 + 1, 1, 'meses')
    and (select count(*) from pg_temp.llamadas where que = 'cobro_huerfano') = n
    and (select abono_id = ab4 and plan_codigo = 'mes' and forma = 'debito' from cobros.pagos where mp_pago_id = 'MP-AB1'),
    'cuota del débito de un abono: ' || j::text);
  perform pg_temp.chk('A36', pg_temp.err(format('update cobros.debitos set objeto_id = %L where id = %L', o1, d1)) like '%debitos_objeto_o_abono%'
    and pg_temp.err(format('insert into cobros.pagos (cuenta, objeto_id, abono_id, concepto, monto) values (''cuenta_b'', %L, %L, ''x'', 1)', o1, ab4))
        like '%pagos_objeto_o_abono%', 'objeto y abono a la vez');
  -- funciones del servidor para el programa: alta, datos, ajuste al precio y baja
  insert into auth.users (id, email, aud, role, email_confirmed_at) values (uw, 'paq-uw@prueba.local', 'authenticated', 'authenticated', now());
  ab5 := cobros.alta_de_abono('cuenta_a', 'mensual', uw);
  perform pg_temp.chk('A37', (select pagador_id = uw and prueba and pagado_hasta = hoy - 1 from cobros.abonos where id = ab5)
    and pg_temp.err('select cobros.alta_de_abono(''cuenta_a'', ''mensual'', null)') like '%pagador_invalido%'
    and pg_temp.err(format('select cobros.alta_de_abono(''cuenta_a'', ''mensual'', %L)', gen_random_uuid())) like '%pagador_invalido%'
    and pg_temp.err(format('select cobros.alta_de_abono(''cuenta_a'', ''mensual'', %L)', uw)) like '%ya_tiene_abono%'
    and pg_temp.err(format('select cobros.alta_de_abono(''cuenta_a'', ''no_hay'', %L)', u3)) like '%sin_plan%', 'alta del abono por el servidor');
  select x.cuenta || '/' || x.plan_codigo || '/' || x.plan_nombre || '/' || x.precio || '/' || x.moneda || '/' || (x.pagador_id = u2)
    into s from cobros.datos_de_abono(ab4) x;
  perform pg_temp.chk('A38', s = 'cuenta_b/mes/Plan de un mes/2000.00/ARS/true'
    and not exists (select 1 from cobros.datos_de_abono(gen_random_uuid())), 'datos del abono: ' || coalesce(s, 'nulo'));
  insert into cobros.planes (cuenta, codigo, nombre, precio, rige_desde, duracion, duracion_en, gracia_habiles, prueba_dias)
  values ('cuenta_b', 'mes', 'Plan de un mes', 2500, hoy, 1, 'meses', false, 14);
  n := cobros.ajustar_debitos_al_precio('cuenta_b', 'mes'); n2 := cobros.ajustar_debitos_al_precio('cuenta_b', 'mes');
  perform pg_temp.chk('A39', n = 1 and n2 = 0 and cobros.ajustar_debitos_al_precio('cuenta_b', 'no_hay') = 0
    and (select count(*) from cobros.pedidos_mp where debito_id = d1 and estado = 'pendiente' and tipo = 'cambiar_monto'
         and monto = 2500 and motivo = 'cambio_de_precio') = 1, 'ajustar los débitos al precio: ' || n || '/' || n2);
  perform pg_temp.chk('A40', pg_temp.err(format('select cobros.baja_de_abono(%L, %L)', ab4, u1)) like '%abono_inexistente%'
    and pg_temp.err(format('select cobros.baja_de_abono(%L, null)', ab4)) like '%abono_inexistente%', 'baja de un abono ajeno');
  j := cobros.baja_de_abono(ab4, u2, 'baja');
  perform pg_temp.chk('A41', (j->>'baja')::boolean and (j->>'debitos')::integer = 1 and (select baja_pedida_en is not null from cobros.abonos where id = ab4)
    and (select count(*) from cobros.pedidos_mp where debito_id = d1 and estado = 'pendiente') = 1
    and exists (select 1 from cobros.pedidos_mp where debito_id = d1 and estado = 'pendiente' and tipo = 'cancelar' and motivo = 'baja')
    and ((cobros.baja_de_abono(ab4, u2))->>'debitos')::integer = 0, 'baja con débito: ' || j::text);
  j := cobros.baja_de_abono(ab5, uw);
  perform pg_temp.chk('A42', not (j->>'baja')::boolean and j->>'motivo' = 'no_al_dia' and (j->>'debitos')::integer = 0
    and (select baja_pedida_en is null from cobros.abonos where id = ab5), 'baja sin estar al día: ' || j::text);
  -- A1 (revisión 24/11): una cuota del débito que entra después de la baja no la anula ni suma días: queda para revisar
  select pagado_hasta into d0 from cobros.abonos where id = ab4;
  j := cobros.aplicar_pago('cuenta_b', null, 'aprobado', 2000, 'ARS', null, 'MP-AB2', now(), 'SUS-AB');
  perform pg_temp.chk('A43', j->>'resultado' = 'para_revisar' and j->>'motivo' = 'cobro_tras_baja'
    and (select pagado_hasta from cobros.abonos where id = ab4) = d0
    and (select baja_pedida_en is not null from cobros.abonos where id = ab4)
    and (select estado = 'aprobado' and para_revisar and revisar_motivo = 'cobro_tras_baja' and periodo_desde is null
         from cobros.pagos where mp_pago_id = 'MP-AB2')
    and exists (select 1 from cobros.revisiones r join cobros.pagos g on g.id = r.pago_id
                where g.mp_pago_id = 'MP-AB2' and r.motivo = 'cobro_tras_baja'), 'cuota después de la baja: ' || j::text);
  -- A1: el "cancelar" que llegó a 10 intentos vuelve a la cola (tarea diaria); una sola vez por débito
  select q.id into q1 from cobros.pedidos_mp q where q.debito_id = d1 and q.tipo = 'cancelar' and q.estado = 'pendiente';
  for n in 1..10 loop perform cobros.confirmar_pedido(q1, false, 'no respondió'); end loop;
  n := cobros_privado.reponer_cancelaciones_fallidas(); n2 := cobros_privado.reponer_cancelaciones_fallidas();
  perform pg_temp.chk('A44', n = 1 and n2 = 0
    and (select estado = 'pendiente' and intentos = 0 and ultimo_error like 'repuesto:%' from cobros.pedidos_mp where id = q1)
    and exists (select 1 from cobros.pedidos_pendientes(200) x where x.id = q1), 'reponer la cancelación fallida: ' || n || '/' || n2);
  perform cobros.confirmar_pedido(q1, true);
  perform cobros.registrar_debito_de_abono('cuenta_b', ab4, 'SUS-AB', 2000, 'cancelado');
  -- M2: una cuota del débito más barata que el precio vigente (2500 desde A39) no suma un período completo
  select pagado_hasta into d0 from cobros.abonos where id = ab2;
  perform cobros.registrar_debito_de_abono('cuenta_b', ab2, 'SUS-M2', 2000, 'activo');
  j := cobros.aplicar_pago('cuenta_b', null, 'aprobado', 2000, 'ARS', null, 'MP-M2', now(), 'SUS-M2');
  perform pg_temp.chk('A45', j->>'resultado' = 'para_revisar' and j->>'motivo' = 'monto_menor_al_precio'
    and (select pagado_hasta from cobros.abonos where id = ab2) = d0
    and (select para_revisar and revisar_motivo = 'monto_menor_al_precio' from cobros.pagos where mp_pago_id = 'MP-M2'),
    'cuota con el precio viejo: ' || j::text);
  perform cobros.registrar_debito_de_abono('cuenta_b', ab2, 'SUS-M2', 2500, 'activo');
  j := cobros.aplicar_pago('cuenta_b', null, 'aprobado', 2500, 'ARS', null, 'MP-M2B', now(), 'SUS-M2');
  perform pg_temp.chk('A46', (select pagado_hasta from cobros.abonos where id = ab2) > d0
    and (select not para_revisar and periodo_desde is not null from cobros.pagos where mp_pago_id = 'MP-M2B'),
    'cuota con el precio vigente: ' || j::text);
  -- M1: un segundo débito activo del mismo abono se anota, se pide cancelarlo y su cuota no suma
  select pagado_hasta into d0 from cobros.abonos where id = ab2;
  d2 := cobros.registrar_debito_de_abono('cuenta_b', ab2, 'SUS-M1', 2500, 'activo');
  j := cobros.aplicar_pago('cuenta_b', null, 'aprobado', 2500, 'ARS', null, 'MP-M1', now(), 'SUS-M1');
  perform pg_temp.chk('A47', exists (select 1 from cobros.pedidos_mp where debito_id = d2 and tipo = 'cancelar'
                                      and motivo = 'debito_repetido' and estado = 'pendiente')
    and exists (select 1 from cobros.historial where resultado = 'debito_repetido' and detalle->>'debito' = d2::text)
    and not exists (select 1 from cobros.pedidos_mp q join cobros.debitos x on x.id = q.debito_id
                    where x.mp_suscripcion_id = 'SUS-M2' and q.tipo = 'cancelar')
    and (select pagado_hasta from cobros.abonos where id = ab2) = d0
    and (select para_revisar and revisar_motivo = 'debito_cancelado' from cobros.pagos where mp_pago_id = 'MP-M1'),
    'débito repetido: ' || j::text);
  -- M4: número de intento del alta del débito, guardado por abono
  perform pg_temp.chk('A48', cobros.nuevo_intento_de_debito(ab2) = 1 and cobros.nuevo_intento_de_debito(ab2) = 2
    and cobros.nuevo_intento_de_debito(ab4) = 1
    and pg_temp.err(format('select cobros.nuevo_intento_de_debito(%L)', gen_random_uuid())) like '%abono_inexistente%',
    'número de intento del alta');
  -- devoluciones que siguen pedidas: las lista para reintentar, solo de su cuenta y después de un minuto
  dv := cobros_privado.pedir_devolucion((select id from cobros.pagos where mp_pago_id = 'MP-M2B'), 100, 'pedido_de_prueba', null);
  select count(*) into n from cobros.devoluciones_pendientes('cuenta_b', 100) x where x.id = dv;
  update cobros.devoluciones set creado_en = now() - interval '2 minutes' where id = dv;
  select count(*) into n2 from cobros.devoluciones_pendientes('cuenta_b', 100) x where x.id = dv;
  select count(*) into n3 from cobros.devoluciones_pendientes('cuenta_a', 100) x where x.id = dv;
  perform cobros.registrar_devolucion(dv, 'hecha', 'MP-DEV-P');
  perform pg_temp.chk('A49', n = 0 and n2 = 1 and n3 = 0
    and not exists (select 1 from cobros.devoluciones_pendientes('cuenta_b', 100) x where x.id = dv),
    'devoluciones pendientes: ' || n || '/' || n2 || '/' || n3);
  -- A1 (segunda vuelta): baja, volver a activar con un débito nuevo y la cuota suma
  insert into auth.users (id, email, aud, role, email_confirmed_at) values (uv, 'paq-uv@prueba.local', 'authenticated', 'authenticated', now());
  ab6 := cobros.alta_de_abono('cuenta_b', 'mes', uv);
  d2 := cobros.registrar_debito_de_abono('cuenta_b', ab6, 'SUS-R1', 2500, 'activo');
  j := cobros.baja_de_abono(ab6, uv);
  b := pg_temp.err(format('select cobros.retomar_abono(%L, %L)', ab6, u1)) like '%abono_inexistente%';
  b := b and cobros.retomar_abono(ab6, uv) and not cobros.retomar_abono(ab6, uv);
  perform cobros.confirmar_pedido((select id from cobros.pedidos_mp where debito_id = d2 and estado = 'pendiente'), true);
  perform cobros.registrar_debito_de_abono('cuenta_b', ab6, 'SUS-R1', 2500, 'cancelado');
  select pagado_hasta into d0 from cobros.abonos where id = ab6;
  d2 := cobros.registrar_debito_de_abono('cuenta_b', ab6, 'SUS-R2', 2500, 'activo');
  j2 := cobros.aplicar_pago('cuenta_b', null, 'aprobado', 2500, 'ARS', null, 'MP-R2', now(), 'SUS-R2');
  perform pg_temp.chk('A50', (j->>'baja')::boolean and b and j2->>'resultado' = 'aplicado'
    and (select baja_pedida_en is null and pagado_hasta > d0 from cobros.abonos where id = ab6)
    and (select not para_revisar and periodo_desde is not null from cobros.pagos where mp_pago_id = 'MP-R2'),
    'volver a activar después de la baja: ' || j::text || ' ' || j2::text);
  -- A1 (segunda vuelta): baja con un débito que estaba sin autorizar; cuando cobra, queda para revisar y se cancela
  j := cobros.baja_de_abono(ab6, uv);
  perform cobros.confirmar_pedido((select id from cobros.pedidos_mp where debito_id = d2 and estado = 'pendiente'), true);
  perform cobros.registrar_debito_de_abono('cuenta_b', ab6, 'SUS-R2', 2500, 'cancelado');
  select pagado_hasta into d0 from cobros.abonos where id = ab6;
  d2 := cobros.registrar_debito_de_abono('cuenta_b', ab6, 'SUS-R3', 2500, 'activo');   -- se autorizó después de la baja
  n := (select count(*) from cobros.pedidos_mp where debito_id = d2);
  j2 := cobros.aplicar_pago('cuenta_b', null, 'aprobado', 2500, 'ARS', null, 'MP-R3', now(), 'SUS-R3');
  perform cobros.aplicar_pago('cuenta_b', null, 'aprobado', 2500, 'ARS', null, 'MP-R3B', now(), 'SUS-R3');
  perform pg_temp.chk('A51', (j->>'baja')::boolean and n = 0
    and (select pagado_hasta from cobros.abonos where id = ab6) = d0
    and (select baja_pedida_en is not null from cobros.abonos where id = ab6)
    and (select count(*) from cobros.pedidos_mp where debito_id = d2 and tipo = 'cancelar' and motivo = 'cobro_tras_baja'
         and estado = 'pendiente') = 1
    and (select count(*) from cobros.pedidos_mp where debito_id = d2) = 1,
    'débito vivo después de la baja: ' || j2::text);
  -- aplicar_pago contesta para_revisar (con el motivo) y deja el pago y su revisión como con el gancho de la app
  perform pg_temp.chk('A52', j2->>'resultado' = 'para_revisar' and j2->>'motivo' = 'cobro_tras_baja'
    and (select estado = 'aprobado' and para_revisar and revisar_motivo = 'cobro_tras_baja' from cobros.pagos where mp_pago_id = 'MP-R3')
    and exists (select 1 from cobros.revisiones r join cobros.pagos g on g.id = r.pago_id where g.mp_pago_id = 'MP-R3')
    and (select resultado from cobros.historial h join cobros.pagos g on g.id = h.pago_id
         where g.mp_pago_id = 'MP-R3' and h.estado = 'aprobado') = 'para_revisar',
    'aplicar_pago con una cuota para revisar: ' || j2::text);

  -- =================================================================== borrado de un usuario: nunca frena y todo queda sin dueño
  j := cobros_privado.abrir_pago('cuenta_a', o7, ux, 'Objeto siete', 100, 'ARS'); gx := (j->>'id')::uuid;
  perform cobros.aplicar_pago('cuenta_a', gx, 'aprobado', 100, 'ARS', 'ORD-X7', 'MP-X7', now());
  d2 := cobros.registrar_debito('cuenta_a', o7, 'SUS-X', 100, 'activo');
  dv := cobros_privado.pedir_devolucion(gx, 100, 'pedido_de_prueba', ux);
  abx := cobros_privado.crear_abono('cuenta_a', 'mensual', ux);
  perform set_config('request.jwt.claims', json_build_object('sub', ux, 'role', 'authenticated')::text, true);
  update cobros.abonos set objeto_id = o7 where id = abx;
  perform set_config('request.jwt.claims', '', true);
  delete from auth.users where id = ux;
  perform pg_temp.chk('B1', not exists (select 1 from auth.users where id = ux)
    and (select pagador_id is null from cobros.pagos where id = gx) and (select pagador_id is null from cobros.debitos where id = d2)
    and (select pagador_id is null and pedida_por is null from cobros.devoluciones where id = dv)
    and (select pagador_id is null from cobros.abonos where id = abx)
    and exists (select 1 from cobros.cambios where tabla = 'abonos' and fila_id = abx)
    and not exists (select 1 from cobros.cambios where quien = ux),
    'el borrado dejó filas con dueño');
  perform pg_temp.chk('B2', exists (select 1 from cobros.pedidos_mp where debito_id = d2 and tipo = 'cancelar' and motivo = 'cuenta_borrada'
    and estado = 'pendiente'), 'al borrar no se pidió la baja del débito');
  perform pg_temp.chk('B3', exists (select 1 from pg_trigger t where t.tgrelid = 'auth.users'::regclass and t.tgname = 'cobros_al_borrar_usuario'
    and t.tgenabled <> 'D' and (t.tgtype & 2) = 2 and (t.tgtype & 8) = 8), 'falta el disparador antes de borrar');
  -- una falla adentro no frena el borrado y deja el rastro
  d2 := cobros.registrar_debito('cuenta_a', o4, 'SUS-Y', 100, 'activo');
  update cobros.debitos set pagador_id = uy where id = d2;
  alter table cobros.pedidos_mp add constraint zz_prueba_paquete check (tipo <> 'cancelar') not valid;
  begin delete from auth.users where id = uy; s := null; exception when others then s := sqlstate || ' ' || sqlerrm; end;
  alter table cobros.pedidos_mp drop constraint zz_prueba_paquete;
  perform pg_temp.chk('B4', s is null and not exists (select 1 from auth.users where id = uy)
    and exists (select 1 from cobros.historial where resultado = 'error_al_borrar_usuario' and cuenta is null and detalle->>'usuario' = uy::text),
    'una falla frenó el borrado: ' || coalesce(s, 'sin rastro'));

  -- =================================================================== correcciones de la revisión de seguridad (tanda 11)
  insert into pg_temp.objetos (id, pagador, acepta_debito) values (w1, u2, false), (w2, u2, false), (w3, u2, false),
    (w4, u2, false), (w5, u2, false), (w6, u2, true);
  -- V1 (M1): un segundo cobro aprobado del mismo pago, con otra order, no se pierde como "repetido"
  j := cobros_privado.abrir_pago('cuenta_a', w1, u2, 'W uno', 100, 'ARS'); gx := (j->>'id')::uuid;
  perform cobros.registrar_order(gx, 'ORD-W1A', 'https://pago.prueba/w1', now() + interval '1 day');
  j := cobros.aplicar_pago('cuenta_a', gx, 'aprobado', 100, 'ARS', 'ORD-W1B', 'MP-W1B', now());
  j2 := cobros.aplicar_pago('cuenta_a', gx, 'aprobado', 100, 'ARS', 'ORD-W1A', 'MP-W1A', now());
  s := cobros.aplicar_pago('cuenta_a', gx, 'aprobado', 100, 'ARS', 'ORD-W1B', 'MP-W1B', now())->>'resultado';
  perform pg_temp.chk('V1', j->>'motivo' = 'otra_operacion' and j2->>'resultado' = 'para_revisar' and j2->>'motivo' = 'otro_cobro'
    and s = 'repetido' and (select count(*) from cobros.revisiones where pago_id = gx) = 2
    and exists (select 1 from cobros.historial where resultado = 'otro_cobro' and mp_order_id = 'ORD-W1A'),
    'otro cobro del mismo pago: ' || j::text || ' / ' || j2::text || ' / ' || coalesce(s, ''));
  -- V2 (M2): un solo cobro puntual pendiente por objeto y cuenta; abrir_pago devuelve el que ya está
  j := cobros_privado.abrir_pago('cuenta_a', w2, u2, 'W dos', 100, 'ARS');
  s := pg_temp.err(format('insert into cobros.pagos (cuenta, objeto_id, concepto, monto) values (''cuenta_a'', %L, ''x'', 100)', w2));
  j2 := cobros_privado.abrir_pago('cuenta_a', w2, u2, 'W dos', 100, 'ARS');
  perform pg_temp.chk('V2', s like '%pagos_un_pendiente_por_objeto%' and j2->>'id' = j->>'id'
    and (select count(*) from cobros.pagos where objeto_id = w2 and estado = 'pendiente') = 1, 'dos pendientes del mismo objeto: ' || coalesce(s, 'se pudo'));
  -- V3 (M3): solo se devuelve un pago aprobado, por hasta lo cobrado; una devolución hecha no pisa un contracargo
  j := cobros_privado.abrir_pago('cuenta_a', w3, u2, 'W tres', 100, 'ARS'); gx := (j->>'id')::uuid;
  s := pg_temp.err(format('select cobros_privado.pedir_devolucion(%L, 100, ''prueba'', null)', gx));
  perform cobros.aplicar_pago('cuenta_a', gx, 'aprobado', 100, 'ARS', 'ORD-W3', 'MP-W3', now());
  s2 := pg_temp.err(format('select cobros_privado.pedir_devolucion(%L, 101, ''prueba'', null)', gx));
  dv := cobros_privado.pedir_devolucion(gx, 100, 'prueba', null);
  perform cobros.aplicar_pago('cuenta_a', gx, 'contracargo', 100, 'ARS', 'ORD-W3', 'MP-W3', now());
  perform cobros.registrar_devolucion(dv, 'hecha', 'MP-DEV-W3');
  perform pg_temp.chk('V3', s like '%pago_no_aprobado%' and s2 like '%monto_invalido%'
    and (select estado from cobros.pagos where id = gx) = 'contracargo'
    and exists (select 1 from cobros.historial where resultado = 'devolucion_con_pago_contracargo' and detalle->>'pago' = gx::text)
    and pg_temp.err(format('select cobros_privado.pedir_devolucion(%L, 1, ''otro'', null)', gx)) like '%pago_no_aprobado%',
    'devoluciones: ' || coalesce(s, 'nulo') || ' / ' || coalesce(s2, 'nulo') || ' / ' || (select estado from cobros.pagos where id = gx));
  -- V5 (M5): rechazo y después aprobado de la misma order (reintento en la misma página) o del mismo pago del débito
  j := cobros_privado.abrir_pago('cuenta_a', w4, u2, 'W cuatro', 100, 'ARS'); gx := (j->>'id')::uuid;
  perform cobros.registrar_order(gx, 'ORD-W4', 'https://pago.prueba/w4', now() + interval '1 day');
  perform cobros.aplicar_pago('cuenta_a', gx, 'rechazado', 100, 'ARS', 'ORD-W4', 'MP-W4A', now());
  j := cobros.aplicar_pago('cuenta_a', gx, 'aprobado', 100, 'ARS', 'ORD-W4', 'MP-W4B', now());
  d2 := cobros.registrar_debito('cuenta_a', w6, 'SUS-W6', 100, 'activo');
  perform cobros.aplicar_pago('cuenta_a', null, 'rechazado', 100, 'ARS', null, 'MP-W6', now(), 'SUS-W6');
  j2 := cobros.aplicar_pago('cuenta_a', null, 'aprobado', 100, 'ARS', null, 'MP-W6', now(), 'SUS-W6');
  perform pg_temp.chk('V5', j->>'resultado' = 'aplicado' and (select estado from pg_temp.objetos where id = w4) = 'abierto'
    and j2->>'resultado' = 'aplicado' and (select primer_rechazo_en is null from cobros.debitos where id = d2),
    'reintento después de un rechazo: ' || j::text || ' / ' || j2::text);
  -- V6 (M6): un aprobado que llega después de la devolución no vuelve el pago a aprobado
  j := cobros_privado.abrir_pago('cuenta_a', w5, u2, 'W cinco', 100, 'ARS'); gx := (j->>'id')::uuid;
  perform cobros.aplicar_pago('cuenta_a', gx, 'devuelto', 100, 'ARS', 'ORD-W5', 'MP-W5', now());
  j := cobros.aplicar_pago('cuenta_a', gx, 'aprobado', 100, 'ARS', 'ORD-W5', 'MP-W5', now());
  perform pg_temp.chk('V6', j->>'resultado' = 'anotado' and (select estado = 'devuelto' and not para_revisar from cobros.pagos where id = gx)
    and (select estado from pg_temp.objetos where id = w5) = 'libre', 'aprobado después de devuelto: ' || j::text);
  -- V7 (B1): un pase que dice service_role con el rol de la conexión authenticated no da el abono de otro
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true); execute 'set local role authenticated';
  select count(*) into n from cobros.estado_de_mi_abono('cuenta_a', u1);
  execute 'reset role'; perform set_config('request.jwt.claims', '', true);
  perform pg_temp.como(SRV); select count(*) into n2 from cobros.estado_de_mi_abono('cuenta_a', u1); execute 'reset role';
  perform pg_temp.chk('V7', n = 0 and n2 = 1, 'pase falso: ' || n || ' / servidor: ' || n2);
  -- V8 (B2): una función nueva en los esquemas del paquete nace cerrada para todos
  create function cobros.zz_funcion_nueva() returns integer language sql security definer set search_path = '' as 'select 1';
  create function cobros_ganchos.zz_funcion_nueva() returns integer language sql security definer set search_path = '' as 'select 1';
  perform pg_temp.chk('V8', not has_function_privilege('authenticated', 'cobros.zz_funcion_nueva()', 'execute')
    and not has_function_privilege('anon', 'cobros.zz_funcion_nueva()', 'execute')
    and not has_function_privilege('service_role', 'cobros.zz_funcion_nueva()', 'execute')
    and not has_function_privilege('authenticated', 'cobros_ganchos.zz_funcion_nueva()', 'execute')
    and exists (select 1 from pg_event_trigger where evtname = 'cobros_cierra_funciones_nuevas' and evtenabled <> 'D'),
    'una función nueva nació abierta');
  drop function cobros.zz_funcion_nueva();
  drop function cobros_ganchos.zz_funcion_nueva();
  -- V4 (M4): un gancho de abonos de la app que falla no frena el borrado de la cuenta (queda el rastro)
  ab5 := cobros_privado.crear_abono('cuenta_b', 'mes', uz);
  create or replace function cobros_ganchos.al_cambiar_abono(p_antes cobros.abonos, p_despues cobros.abonos) returns void
  language plpgsql security definer set search_path = '' as $g$
  begin
    raise exception 'gancho_de_prueba_falla';
  end $g$;
  begin delete from auth.users where id = uz; s := null; exception when others then s := sqlerrm; end;
  perform pg_temp.chk('V4', s is null and not exists (select 1 from auth.users where id = uz)
    and (select pagador_id is null from cobros.abonos where id = ab5)
    and exists (select 1 from cobros.historial where resultado = 'error_gancho_abono' and detalle->>'abono' = ab5::text)
    and pg_temp.err(format('update cobros.abonos set cortesia = true where id = %L', ab5)) like '%gancho_de_prueba_falla%',
    'el gancho de abonos frenó el borrado: ' || coalesce(s, 'sin rastro'));

  -- =================================================================== 007: arreglos de la revisión adversarial (25/11/2026)
  insert into pg_temp.objetos (id, pagador, acepta_debito) values (p7o1, u1, true), (p7o2, u2, false), (p7o3, u2, false);
  -- P7-1: cuota aprobada hace menos de 30 minutos de un débito que no está anotado: falla sin dejar nada (se reintenta)
  s := pg_temp.err('select cobros.aplicar_pago(''cuenta_a'', null, ''aprobado'', 900, ''ARS'', null, ''MP-P7-1'', now(), ''SUS-P7-1'')');
  perform pg_temp.chk('P7-1', s = 'debito_por_anotar' and not exists (select 1 from cobros.historial where detalle->>'mp_pago_id' = 'MP-P7-1')
    and not exists (select 1 from pg_temp.llamadas where que = 'cobro_huerfano' and dato->>'mp_pago_id' = 'MP-P7-1'),
    'cuota de un débito por anotar: ' || coalesce(s, 'se pudo'));
  -- P7-2: anotado el débito, la misma cuota se aplica
  p7d := cobros.registrar_debito('cuenta_a', p7o1, 'SUS-P7-1', 900, 'activo');
  j := cobros.aplicar_pago('cuenta_a', null, 'aprobado', 900, 'ARS', null, 'MP-P7-1', now(), 'SUS-P7-1');
  perform pg_temp.chk('P7-2', j->>'resultado' = 'aplicado', 'la cuota no se aplicó con el débito anotado: ' || j::text);
  -- P7-3: cambio de monto: la cuota con el monto de antes se aplica con lo cobrado; otro monto, para revisar
  update cobros.debitos set monto = 1000 where id = p7d;
  j := cobros.aplicar_pago('cuenta_a', null, 'aprobado', 900, 'ARS', null, 'MP-P7-2', now(), 'SUS-P7-1');
  j2 := cobros.aplicar_pago('cuenta_a', null, 'aprobado', 950, 'ARS', null, 'MP-P7-3', now(), 'SUS-P7-1');
  perform pg_temp.chk('P7-3', j->>'resultado' = 'aplicado' and (select monto from cobros.pagos where mp_pago_id = 'MP-P7-2') = 900
    and (select monto_anterior = 900 and monto_cambiado_en is not null from cobros.debitos where id = p7d)
    and j2->>'motivo' = 'monto_distinto', 'monto de antes del cambio: ' || j::text || ' / ' || j2::text);
  -- P7-4: el monto de un pedido de cambio (Mercado Pago ya cobra el nuevo y la base no lo anotó)
  insert into cobros.pedidos_mp (cuenta, tipo, motivo, debito_id, mp_suscripcion_id, monto)
    values ('cuenta_a', 'cambiar_monto', 'precio', p7d, 'SUS-P7-1', 1200);
  j := cobros.aplicar_pago('cuenta_a', null, 'aprobado', 1200, 'ARS', null, 'MP-P7-4', now(), 'SUS-P7-1');
  perform pg_temp.chk('P7-4', j->>'resultado' = 'aplicado' and (select monto from cobros.pagos where mp_pago_id = 'MP-P7-4') = 1200,
    'monto del pedido de cambio: ' || j::text);
  -- P7-5: otro cobro del mismo pago con otra order: un pago propio para revisar, con esa order; el aviso repetido no suma
  j := cobros_privado.abrir_pago('cuenta_a', p7o2, u2, 'P7 dos', 300, 'ARS'); p7g := (j->>'id')::uuid;
  perform cobros.registrar_order(p7g, 'ORD-P7-A', 'https://pago.prueba/p7', now() + interval '1 day');
  j := cobros.aplicar_pago('cuenta_a', p7g, 'aprobado', 300, 'ARS', 'ORD-P7-A', 'MP-P7-A', now());
  j2 := cobros.aplicar_pago('cuenta_a', p7g, 'aprobado', 300, 'ARS', 'ORD-P7-B', 'MP-P7-B', now());
  s := cobros.aplicar_pago('cuenta_a', p7g, 'aprobado', 300, 'ARS', 'ORD-P7-B', 'MP-P7-B', now())->>'resultado';
  select id into p7g2 from cobros.pagos where mp_order_id = 'ORD-P7-B';
  perform pg_temp.chk('P7-5', j->>'resultado' = 'aplicado' and j2->>'motivo' = 'otro_cobro' and s = 'repetido'
    and (select para_revisar and revisar_motivo = 'otro_cobro' and estado = 'aprobado' and aplicado_en is null and objeto_id = p7o2
         and pagador_id = u2 and monto = 300 from cobros.pagos where id = p7g2)
    and (select not para_revisar and aplicado_en is not null from cobros.pagos where id = p7g)
    and (select count(*) from cobros.revisiones where pago_id = p7g2 and motivo = 'otro_cobro') = 1
    and not exists (select 1 from cobros.revisiones where pago_id = p7g),
    'otro cobro: ' || j::text || ' / ' || j2::text || ' / ' || coalesce(s, ''));
  -- P7-6: el "devuelto" de esa order va a su pago, no al bueno
  j := cobros.aplicar_pago('cuenta_a', p7g, 'devuelto', 300, 'ARS', 'ORD-P7-B', 'MP-P7-B', now());
  perform pg_temp.chk('P7-6', (select estado from cobros.pagos where id = p7g2) = 'devuelto' and (select estado from cobros.pagos where id = p7g) = 'aprobado',
    'el aviso de la otra order tocó el pago bueno: ' || j::text);
  -- P7-7: una devolución que Mercado Pago no hace: 5 intentos siguen pedida; el sexto, fallo_medio, con el gancho; sigue abierta
  p7dv := cobros_privado.pedir_devolucion(p7g, 300, 'prueba', null);
  for n in 1..5 loop s := cobros.anotar_falla_de_devolucion(p7dv); end loop;
  s2 := cobros.anotar_falla_de_devolucion(p7dv);
  perform pg_temp.chk('P7-7', s = 'pedida' and s2 = 'fallo_medio'
    and (select estado = 'fallo_medio' and intentos = 6 from cobros.devoluciones where id = p7dv)
    and (select count(*) from pg_temp.llamadas where que = 'devolucion_resuelta' and dato->>'devolucion' = p7dv::text and dato->>'estado' = 'fallo_medio') = 1
    and pg_temp.err(format('select cobros_privado.pedir_devolucion(%L, 1, ''prueba'', null)', p7g)) like '%ya_pedida%'
    and pg_temp.err(format('select cobros.anotar_falla_de_devolucion(%L)', p7dv)) like '%devolucion_inexistente%'
    and not exists (select 1 from cobros.devoluciones_pendientes('cuenta_a', 100) x where x.id = p7dv),
    'fallo del medio: ' || coalesce(s, 'nulo') || ' / ' || coalesce(s2, 'nulo'));
  -- P7-8: se cierra a mano
  perform cobros.registrar_devolucion(p7dv, 'manual');
  perform pg_temp.chk('P7-8', (select estado from cobros.devoluciones where id = p7dv) = 'manual' and (select estado from cobros.pagos where id = p7g) = 'devuelto',
    'la devolución fallo_medio no se cerró a mano');
  -- P7-9: el pago ya no está aprobado (contracargo): fallo_medio al primer intento
  j := cobros_privado.abrir_pago('cuenta_a', p7o3, u2, 'P7 tres', 400, 'ARS'); p7g := (j->>'id')::uuid;
  perform cobros.aplicar_pago('cuenta_a', p7g, 'aprobado', 400, 'ARS', 'ORD-P7-C', 'MP-P7-C', now());
  p7dv := cobros_privado.pedir_devolucion(p7g, 400, 'prueba', null);
  perform cobros.aplicar_pago('cuenta_a', p7g, 'contracargo', 400, 'ARS', 'ORD-P7-C', 'MP-P7-C', now());
  s := cobros.anotar_falla_de_devolucion(p7dv);
  perform pg_temp.chk('P7-9', s = 'fallo_medio', 'con el pago en contracargo: ' || coalesce(s, 'nulo'));
  -- P7-10: solo el servidor
  perform pg_temp.p('P7-10a', u1, format('select cobros.anotar_falla_de_devolucion(%L)', p7dv), '42501');
  perform pg_temp.p('P7-10b', null, format('select cobros.anotar_falla_de_devolucion(%L)', p7dv), '42501');
  perform pg_temp.chk('P7-10c', has_function_privilege('service_role', 'cobros.anotar_falla_de_devolucion(uuid, integer)', 'execute')
    and not has_function_privilege('authenticated', 'cobros.anotar_falla_de_devolucion(uuid, integer)', 'execute')
    and not has_function_privilege('service_role', 'cobros_privado.anotar_cambio_de_monto()', 'execute'), 'permisos de 007');

  -- =================================================================== 008: la lista de la revisión diaria de los débitos
  insert into pg_temp.objetos (id, pagador, acepta_debito) values (r8o1, u1, true), (r8o2, u2, true), (r8o3, u2, true);
  r8d1 := cobros.registrar_debito('cuenta_a', r8o1, 'SUS-R8-1', 700, 'activo');
  r8d2 := cobros.registrar_debito('cuenta_a', r8o2, 'SUS-R8-2', 700, 'activo');
  r8d3 := cobros.registrar_debito('cuenta_a', r8o3, 'SUS-R8-3', 700, 'activo');
  -- R8-1: un débito activo sale con su estado y su monto, sin pedido
  perform pg_temp.chk('R8-1', exists (select 1 from cobros.debitos_para_revisar('cuenta_a') x
    where x.mp_suscripcion_id = 'SUS-R8-1' and x.estado = 'activo' and x.monto = 700 and not x.con_pedido), 'el débito activo no salió');
  -- R8-2: con un pedido esperando en la cola sale con con_pedido; hecho el pedido, sin
  perform cobros_privado.pedir_mp('pausar', 'prueba', array[r8d2]);
  b := (select x.con_pedido from cobros.debitos_para_revisar('cuenta_a') x where x.mp_suscripcion_id = 'SUS-R8-2');
  update cobros.pedidos_mp set estado = 'hecho', hecho_en = now() where debito_id = r8d2 and estado = 'pendiente';
  perform pg_temp.chk('R8-2', b and not (select x.con_pedido from cobros.debitos_para_revisar('cuenta_a') x where x.mp_suscripcion_id = 'SUS-R8-2'),
    'con_pedido: ' || coalesce(b::text, 'nulo'));
  -- R8-3: pausado sale; cancelado hace poco sale; cancelado hace más de 40 días no (sí con un tope mayor); con 0 días, ninguno cancelado
  perform cobros.registrar_debito('cuenta_a', r8o2, 'SUS-R8-2', 700, 'pausado');
  perform cobros.registrar_debito('cuenta_a', r8o3, 'SUS-R8-3', 700, 'cancelado');
  b := exists (select 1 from cobros.debitos_para_revisar('cuenta_a') x where x.mp_suscripcion_id = 'SUS-R8-3' and x.estado = 'cancelado');
  update cobros.debitos set baja_en = now() - interval '41 days' where id = r8d3;
  perform pg_temp.chk('R8-3', b
    and exists (select 1 from cobros.debitos_para_revisar('cuenta_a') x where x.mp_suscripcion_id = 'SUS-R8-2' and x.estado = 'pausado')
    and not exists (select 1 from cobros.debitos_para_revisar('cuenta_a') x where x.mp_suscripcion_id = 'SUS-R8-3')
    and exists (select 1 from cobros.debitos_para_revisar('cuenta_a', 50) x where x.mp_suscripcion_id = 'SUS-R8-3')
    and not exists (select 1 from cobros.debitos_para_revisar('cuenta_a', 0) x where x.estado = 'cancelado'),
    'la lista de cancelados no respeta los días');
  -- R8-4: solo los débitos de la cuenta pedida
  perform pg_temp.chk('R8-4', not exists (select 1 from cobros.debitos_para_revisar('cuenta_b') x where x.mp_suscripcion_id like 'SUS-R8-%')
    and not exists (select 1 from cobros.debitos_para_revisar('no_existe')), 'salieron débitos de otra cuenta');
  -- R8-5: solo el servidor
  perform pg_temp.p('R8-5a', u1, 'select * from cobros.debitos_para_revisar(''cuenta_a'')', '42501');
  perform pg_temp.p('R8-5b', null, 'select * from cobros.debitos_para_revisar(''cuenta_a'')', '42501');
  perform pg_temp.p('R8-5c', SRV, 'select * from cobros.debitos_para_revisar(''cuenta_a'')', 'ok');
  perform pg_temp.p('R8-5d', u1, 'select cobros.registrar_debito_revisado(''cuenta_a'', ''SUS-R8-1'', 700, ''cancelado'')', '42501');
  perform pg_temp.p('R8-5e', u1, 'select cobros.debito_revisado(''cuenta_a'', ''SUS-R8-1'')', '42501');
  -- R8-6: copiar el estado consultado: anota si cambió; igual si no; nunca sobre un cancelado ni con un pedido en la cola
  s := cobros.registrar_debito_revisado('cuenta_a', 'SUS-R8-1', 700, 'activo');
  s2 := cobros.registrar_debito_revisado('cuenta_a', 'SUS-R8-1', 700, 'pausado');
  perform pg_temp.chk('R8-6a', s = 'igual' and s2 = 'anotado' and (select estado from cobros.debitos where id = r8d1) = 'pausado',
    'copiar el estado: ' || coalesce(s, 'nulo') || ' / ' || coalesce(s2, 'nulo'));
  update cobros.debitos set baja_en = now() where id = r8d3;
  s := cobros.registrar_debito_revisado('cuenta_a', 'SUS-R8-3', 700, 'activo');
  perform cobros_privado.pedir_mp('reanudar', 'prueba', array[r8d1]);
  s2 := cobros.registrar_debito_revisado('cuenta_a', 'SUS-R8-1', 900, 'cancelado');
  perform pg_temp.chk('R8-6b', s = 'salteado' and s2 = 'salteado' and (select estado from cobros.debitos where id = r8d3) = 'cancelado'
    and (select estado = 'pausado' and monto = 700 from cobros.debitos where id = r8d1),
    'pisó un cancelado o un débito con pedido: ' || coalesce(s, 'nulo') || ' / ' || coalesce(s2, 'nulo'));
  update cobros.pedidos_mp set estado = 'hecho', hecho_en = now() where debito_id = r8d1 and estado = 'pendiente';
  perform pg_temp.chk('R8-6c', cobros.registrar_debito_revisado('cuenta_a', 'SUS-NO-EXISTE', 700, 'activo') = 'sin_debito'
    and cobros.registrar_debito_revisado('cuenta_b', 'SUS-R8-1', 700, 'activo') = 'sin_debito'
    and pg_temp.err('select cobros.registrar_debito_revisado(''cuenta_a'', ''SUS-R8-1'', 700, ''borrado'')') like '%dato_invalido%'
    and pg_temp.err('select cobros.registrar_debito_revisado(''cuenta_a'', ''SUS-R8-1'', 0, ''activo'')') like '%dato_invalido%',
    'datos inválidos o de otra cuenta');
  -- R8-7: las cuotas ya aplicadas vienen en cuotas_conocidas
  perform cobros.registrar_debito('cuenta_a', r8o1, 'SUS-R8-1', 700, 'activo');
  j := cobros.aplicar_pago('cuenta_a', null, 'aprobado', 700, 'ARS', null, 'MP-R8-1', now(), 'SUS-R8-1');
  perform pg_temp.chk('R8-7', j->>'resultado' = 'aplicado'
    and (select x.cuotas_conocidas from cobros.debitos_para_revisar('cuenta_a') x where x.mp_suscripcion_id = 'SUS-R8-1') = '{"MP-R8-1": "aprobado"}'::jsonb
    and (select x.cuotas_conocidas from cobros.debitos_para_revisar('cuenta_a') x where x.mp_suscripcion_id = 'SUS-R8-2') = '{}'::jsonb,
    'cuotas conocidas: ' || j::text);
  -- R8-8: revisado va después de los no revisados del mismo grupo; un débito sin dueño no sale
  update cobros.debitos set alta_en = now() - interval '20 days' where id in (r8d1, r8d2);
  perform cobros.debito_revisado('cuenta_a', 'SUS-R8-1');
  insert into pg_temp.objetos (id, pagador, acepta_debito) values (r8o4, u1, true);
  r8d4 := cobros.registrar_debito('cuenta_a', r8o4, 'SUS-R8-4', 700, 'activo');
  update cobros.debitos set objeto_id = null where id = r8d4;
  perform pg_temp.chk('R8-8', (select revisado_en is not null from cobros.debitos where id = r8d1)
    and (select array_position(a, 'SUS-R8-2') < array_position(a, 'SUS-R8-1') from (select array_agg(x.mp_suscripcion_id) a
         from cobros.debitos_para_revisar('cuenta_a') x) z)
    and not exists (select 1 from cobros.debitos_para_revisar('cuenta_a') x where x.mp_suscripcion_id = 'SUS-R8-4'),
    'orden de la revisión o débito sin dueño');

  -- =================================================================== permisos de cada objeto (PK1 a PK4)
  for rec in select c.relname, c.relrowsecurity from pg_class c join pg_namespace s0 on s0.oid = c.relnamespace
             where s0.nspname = 'cobros' and c.relkind = 'r' order by c.relname loop
    perform pg_temp.chk('PK1-' || rec.relname, rec.relrowsecurity
      and has_table_privilege('service_role', 'cobros.' || rec.relname, 'select')
      and not exists (select 1 from information_schema.role_table_grants g where g.table_schema = 'cobros'
                      and g.table_name = rec.relname and g.grantee in ('anon', 'PUBLIC'))
      and has_table_privilege('authenticated', 'cobros.' || rec.relname, 'select')
          = (rec.relname in ('pagos', 'debitos', 'devoluciones', 'abonos', 'revisiones', 'planes'))
      and not has_table_privilege('authenticated', 'cobros.' || rec.relname, 'insert, update, delete, truncate'),
      'permisos de la tabla ' || rec.relname);
  end loop;
  perform pg_temp.chk('PK1n', (select count(*) from pg_tables where schemaname = 'cobros') = 12, 'cantidad de tablas');
  for rec in select p.oid, p.proname from pg_proc p join pg_namespace s0 on s0.oid = p.pronamespace where s0.nspname = 'cobros' loop
    perform pg_temp.chk('PK2-' || rec.proname, has_function_privilege('service_role', rec.oid, 'execute')
      and not has_function_privilege('anon', rec.oid, 'execute')
      and has_function_privilege('authenticated', rec.oid, 'execute') = (rec.proname = 'estado_de_mi_abono'), 'permisos de ' || rec.proname);
  end loop;
  perform pg_temp.chk('PK2n', (select count(*) from pg_proc p join pg_namespace s0 on s0.oid = p.pronamespace where s0.nspname = 'cobros') = 32,
    'cantidad de funciones del servidor');
  select count(*), coalesce(string_agg(p.proname, ', '), '') into n, s from pg_proc p join pg_namespace s0 on s0.oid = p.pronamespace
    where s0.nspname in ('cobros_privado', 'cobros_ganchos')
      and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute')
           or has_function_privilege('service_role', p.oid, 'execute'));
  perform pg_temp.chk('PK3', n = 0, 'funciones internas o ganchos ejecutables: ' || s);
  select count(*) into n from pg_proc p join pg_namespace s0 on s0.oid = p.pronamespace
    where s0.nspname in ('cobros', 'cobros_privado', 'cobros_ganchos')
      and not (p.prosecdef and coalesce(p.proconfig, '{}') @> array['search_path=""']);
  perform pg_temp.chk('PK4', n = 0 and (select count(*) from pg_proc p join pg_namespace s0 on s0.oid = p.pronamespace
    where s0.nspname = 'cobros_ganchos') = 7, n || ' funciones sin security definer o sin search_path vacío');

  -- =================================================================== ataque por tabla (M8): u3 no tiene nada
  for rec in select c.relname from pg_class c join pg_namespace s0 on s0.oid = c.relnamespace
             where s0.nspname = 'cobros' and c.relkind = 'r' order by c.relname loop
    perform pg_temp.como(u3);
    begin
      execute format('select count(*) from cobros.%I', rec.relname) into n;
      s := 'filas=' || n;
    exception when others then n := 0; s := sqlstate;
    end;
    execute 'reset role'; perform set_config('request.jwt.claims', '', true);
    perform pg_temp.chk('AT-' || rec.relname || '-leer', n = 0 and (s = 'filas=0' or s = '42501'), 'u3 leyó ' || rec.relname || ': ' || s);
    perform pg_temp.p('AT-' || rec.relname || '-escribir', u3, format('insert into cobros.%I default values', rec.relname), '42501');
  end loop;
  perform pg_temp.p('AT-anon', null, 'select count(*) from cobros.pagos', '42501');
  perform pg_temp.como(u2); select count(*) into n from cobros.estado_de_mi_abono('cuenta_b', u1); execute 'reset role';
  perform pg_temp.chk('AT-abono-ajeno', n = 0, 'u2 leyó el abono de u1');
  perform pg_temp.como(u2); select count(*) into n from cobros.pagos where pagador_id is distinct from u2; execute 'reset role';
  perform pg_temp.chk('AT-pagos-ajenos', n = 0, 'u2 leyó pagos de otros: ' || n);

  -- =================================================================== resultado
  select count(*) filter (where estado = 'bien'), count(*) filter (where estado <> 'sale'),
         coalesce(string_agg(case when estado = 'falla' then '[' || num || ' ' || coalesce(detalle, '') || ']' end, ' ' order by orden), '')
    into v_ok, v_total, v_fallas from res;
  raise exception 'RESULTADO: % de % bien | SALEN: % | FALLAS: %', v_ok, v_total, (select count(*) from res where estado = 'sale'),
    case when v_fallas = '' then 'ninguna' else v_fallas end;
end $$;
