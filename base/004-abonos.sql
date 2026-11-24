-- =====================================================================================
-- Paquete de cobro con Mercado Pago · base · 004 · cuota por período ("abonos")
-- Una persona paga una cuota cada tanto y el paquete lleva hasta cuándo tiene pagado, cuándo vence, si está en
-- cortesía, en prueba, vencida o cortada. Se usa cargando planes (cobros.planes) y creando abonos con
-- cobros_privado.crear_abono. Una app que no carga planes no usa nada de esto y no le cuesta nada.
-- Reglas:
--   * pagado_hasta = último día cubierto; vencimiento = pagado_hasta + 1.
--   * Al acreditar: el período empieza en el vencimiento si todavía no pasó, o el día en que aprobó Mercado Pago si ya
--     pasó; dura lo del plan que regía el día en que se armó el cobro (en días o en meses de calendario).
--   * Se puede pagar desde (vencimiento − ventana); en cortesía, nunca.
--   * Gracia: N días hábiles (lunes a viernes) o corridos después del vencimiento; después, cortado. Con la baja pedida
--     o en la prueba (nunca pagó), sin gracia: el corte es el día del vencimiento.
--   * Prueba gratis: un abono nuevo queda cubierto N días (0 a 60) y marcado "prueba" hasta su primer pago.
--   * Cortesía (con o sin fecha); al salir, la primera cuota vence el día N del mes siguiente; acortarla o quitarla
--     devuelve los días desde el "pagado hasta" propio (pagado_propio).
--   * Baja sin renovación: corte el día del vencimiento; se anula sola con un pago creado después de pedirla; no se
--     puede en cortesía ni sin estar al día.
--   * Devolución o contracargo (por aviso o por la API): se restan los días que quedan de ese pago y los pagos
--     aprobados que venían después corren su período.
--   * Un solo cobro puntual pendiente por abono; la página se reusa con más de 2 h de vida y el precio vigente.
--   * Todo cambio de planes y abonos queda en cobros.cambios con el valor anterior y el nuevo.
-- Los números de cada regla van en cada plan (dos planes o dos cuentas pueden tener reglas distintas).
-- =====================================================================================

-- ---------------------------------------------------------------- tablas
create table cobros.planes (
  id uuid primary key default gen_random_uuid(),
  cuenta text not null references cobros.cuentas(codigo),
  codigo text not null check (codigo ~ '^[a-z0-9_]{1,40}$'),
  nombre text not null check (char_length(nombre) between 1 and 60),
  precio numeric(12,2) not null check (precio > 0),
  moneda text not null default 'ARS' check (moneda ~ '^[A-Z]{3}$'),
  rige_desde date not null,
  duracion integer not null default 30 check (duracion between 1 and 366),
  duracion_en text not null default 'dias' check (duracion_en in ('dias', 'meses')),
  ventana_dias integer not null default 7 check (ventana_dias between 0 and 60),
  horas_pagina integer not null default 24 check (horas_pagina between 1 and 72),
  gracia_dias integer not null default 5 check (gracia_dias between 0 and 60),
  gracia_habiles boolean not null default true,
  prueba_dias integer not null default 0 check (prueba_dias between 0 and 60),
  dia_salida_cortesia integer not null default 5 check (dia_salida_cortesia between 1 and 28),
  zona text not null default 'America/Argentina/Buenos_Aires',
  creado_en timestamptz not null default now(),
  unique (cuenta, codigo, rige_desde),
  check (duracion_en = 'dias' or duracion <= 24)
);

create table cobros.abonos (
  id uuid primary key default gen_random_uuid(),
  cuenta text not null references cobros.cuentas(codigo),
  plan_codigo text not null check (plan_codigo ~ '^[a-z0-9_]{1,40}$'),
  pagador_id uuid references auth.users(id) on delete set null,          -- al borrar la cuenta, queda sin dueño
  objeto_id uuid,                                                        -- opcional: algo de la app
  pagado_hasta date not null,
  cortesia boolean not null default false,
  cortesia_hasta date,
  pagado_propio date,                -- el "pagado hasta" sin los días que agregó la salida de la cortesía (lo lleva la base)
  prueba boolean not null default false,                                 -- nunca tuvo un pago acreditado
  baja_pedida_en timestamptz,
  creado_en timestamptz not null default now(),
  actualizado_en timestamptz not null default now()
);
create unique index abonos_uno_por_pagador on cobros.abonos (cuenta, pagador_id) where pagador_id is not null;
create index abonos_objeto on cobros.abonos (objeto_id) where objeto_id is not null;

-- Aprobados que no se sumaron (de abono o de objeto): una fila por pago y motivo. La app la reclama, confirma al avisar
-- o la suelta si su aviso falló; un reclamo sin confirmar se vuelve a reclamar a los 15 minutos.
create table cobros.revisiones (
  id uuid primary key default gen_random_uuid(),
  pago_id uuid not null references cobros.pagos(id) on delete cascade,
  motivo text not null check (motivo ~ '^[a-z_]{1,40}$'),
  mp_ref text check (mp_ref is null or char_length(mp_ref) <= 80),
  monto numeric,
  moneda text check (moneda is null or char_length(moneda) <= 3),
  creado_en timestamptz not null default now(),
  reclamada_en timestamptz,
  avisada_en timestamptz,
  unique (pago_id, motivo)
);
create index revisiones_sin_avisar on cobros.revisiones (creado_en) where avisada_en is null;

create table cobros.cambios (
  id bigint generated always as identity primary key,
  tabla text not null check (tabla in ('planes', 'abonos')),
  fila_id uuid not null,
  quien uuid references auth.users(id) on delete set null,
  que text not null,
  antes jsonb,
  despues jsonb,
  creado_en timestamptz not null default now()
);
create index cambios_fila on cobros.cambios (tabla, fila_id, creado_en desc);
create index cambios_quien on cobros.cambios (quien);

-- pagos y débitos: de un objeto o de un abono, nunca de los dos
alter table cobros.pagos add column abono_id uuid references cobros.abonos(id),
  add column plan_codigo text check (plan_codigo is null or plan_codigo ~ '^[a-z0-9_]{1,40}$'),
  add constraint pagos_objeto_o_abono check (objeto_id is null or abono_id is null);
create index pagos_abono on cobros.pagos (abono_id, creado_en desc) where abono_id is not null;
create unique index pagos_un_pendiente_por_abono on cobros.pagos (abono_id)
  where estado = 'pendiente' and forma = 'puntual' and abono_id is not null;
alter table cobros.debitos add column abono_id uuid references cobros.abonos(id),
  add constraint debitos_objeto_o_abono check (objeto_id is null or abono_id is null);
create index debitos_abono on cobros.debitos (abono_id) where abono_id is not null;

do $$
declare t text;
begin
  foreach t in array array['planes', 'abonos', 'revisiones', 'cambios'] loop
    execute format('alter table cobros.%I enable row level security', t);
    execute format('revoke all on cobros.%I from public, anon, authenticated', t);
  end loop;
end $$;

-- ---------------------------------------------------------------- cálculos puros
create or replace function cobros_privado.plan_vigente(p_cuenta text, p_codigo text, p_dia date) returns cobros.planes
language sql stable security definer set search_path = '' as $$
  select p.* from cobros.planes p
  where p.cuenta = p_cuenta and p.codigo = p_codigo and p.rige_desde <= p_dia
  order by p.rige_desde desc limit 1
$$;

create or replace function cobros_privado.zona_de(p_cuenta text, p_codigo text) returns text
language sql stable security definer set search_path = '' as $$
  select coalesce((select p.zona from cobros.planes p where p.cuenta = p_cuenta and p.codigo = p_codigo
                   order by p.rige_desde desc limit 1), 'America/Argentina/Buenos_Aires')
$$;

-- Último día de un período que empieza en p_desde (en días o en meses de calendario).
create or replace function cobros_privado.periodo_hasta(p_desde date, p_duracion integer, p_en text) returns date
language sql immutable security definer set search_path = '' as $$
  select case when p_en = 'meses' then (p_desde + make_interval(months => p_duracion))::date - 1
              else p_desde + p_duracion - 1 end
$$;

-- Primer vencimiento al salir de la cortesía el día p_salida (primer día sin cortesía): el día p_dia del mes siguiente.
create or replace function cobros_privado.primer_vencimiento_cortesia(p_salida date, p_dia integer) returns date
language sql immutable security definer set search_path = '' as $$
  select (date_trunc('month', p_salida) + interval '1 month')::date + (coalesce(p_dia, 5) - 1)
$$;

-- Solo el servidor (y las pruebas, con fechas fijas): estado de un abono para un día. estado: cortesia | al_dia |
-- vencido | cortado. corte = primer día cortado (vacío en cortesía).
create or replace function cobros.calcular_corte(p_pagado_hasta date, p_cortesia boolean, p_cortesia_hasta date,
  p_hoy date, p_baja boolean, p_prueba boolean, p_gracia_dias integer, p_gracia_habiles boolean)
returns table (estado text, vence date, corte date)
language sql immutable security definer set search_path = '' as $$
  with c as (
    select p_pagado_hasta + 1 as vence,
           coalesce(p_cortesia, false) and (p_cortesia_hasta is null or p_cortesia_hasta >= p_hoy) as en_cortesia,
           case when coalesce(p_baja, false) or coalesce(p_prueba, false) or coalesce(p_gracia_dias, 0) <= 0 then p_pagado_hasta + 1
                when not coalesce(p_gracia_habiles, true) then p_pagado_hasta + 1 + p_gracia_dias
                else (select g.d::date
                        from generate_series((p_pagado_hasta + 2)::timestamp, (p_pagado_hasta + 8 + 2 * p_gracia_dias)::timestamp,
                                             interval '1 day') as g(d)
                       where extract(isodow from g.d) < 6
                       order by g.d offset p_gracia_dias - 1 limit 1)
           end as corte)
  select case when c.en_cortesia then 'cortesia' when p_hoy < c.vence then 'al_dia'
              when p_hoy < c.corte then 'vencido' else 'cortado' end,
         c.vence, case when c.en_cortesia then null else c.corte end
  from c
$$;

-- Solo el servidor (y las pruebas): un abono nuevo con p_dias de prueba queda cubierto esos días y marcado "prueba".
create or replace function cobros.calcular_prueba(p_hoy date, p_dias integer) returns table (pagado_hasta date, prueba boolean)
language sql immutable security definer set search_path = '' as $$
  select p_hoy - 1 + least(greatest(coalesce(p_dias, 0), 0), 60), true
$$;

-- ---------------------------------------------------------------- registro de cambios y gancho
create or replace function cobros_privado.registrar_cambio() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_quien uuid := (select auth.uid());
begin
  if tg_op = 'UPDATE' and (to_jsonb(new) - 'actualizado_en') = (to_jsonb(old) - 'actualizado_en') then return null; end if;
  if v_quien is not null and not exists (select 1 from auth.users u where u.id = v_quien) then v_quien := null; end if;
  insert into cobros.cambios (tabla, fila_id, quien, que, antes, despues)
  values (tg_table_name, new.id, v_quien, lower(tg_op),
          case when tg_op = 'UPDATE' then to_jsonb(old) end, to_jsonb(new));
  return null;
end $$;

create or replace function cobros_ganchos.al_cambiar_abono(p_antes cobros.abonos, p_despues cobros.abonos) returns void
language plpgsql security definer set search_path = '' as $$
begin
  return;
end $$;

-- Si el único cambio es que el abono quedó sin dueño (se borró la cuenta del usuario), una falla del gancho no frena el
-- borrado: queda el rastro en el historial.
create or replace function cobros_privado.avisar_cambio_abono() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if old.pagador_id is not null and new.pagador_id is null
     and (to_jsonb(new) - 'actualizado_en' - 'pagador_id') = (to_jsonb(old) - 'actualizado_en' - 'pagador_id') then
    begin
      perform cobros_ganchos.al_cambiar_abono(old, new);
    exception when others then
      begin
        insert into cobros.historial (pago_id, cuenta, estado, origen, resultado, detalle)
        values (null, new.cuenta, 'error', 'interno', 'error_gancho_abono', jsonb_build_object('abono', new.id, 'error', sqlstate));
      exception when others then null;
      end;
    end;
    return null;
  end if;
  if (to_jsonb(new) - 'actualizado_en') <> (to_jsonb(old) - 'actualizado_en') then
    perform cobros_ganchos.al_cambiar_abono(old, new);
  end if;
  return null;
end $$;

-- Antes de guardar: si cambia la cortesía, el "pagado hasta" se recalcula desde el propio.
--   * cortesía pasa a falso estando en cortesía hoy → sale hoy.
--   * cortesía con fecha (en cortesía hoy, o con la fecha de hoy en adelante) → sale el día siguiente a la fecha (o hoy).
--   * Cortesía sin fecha → vuelve al "pagado hasta" propio (la cortesía lo cubre igual). Poner cortesía termina la prueba.
-- Si cambia solo el "pagado hasta" (un pago, una devolución), el propio se corre lo mismo.
create or replace function cobros_privado.salida_cortesia() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_zona text := cobros_privado.zona_de(new.cuenta, new.plan_codigo);
  v_hoy date := cobros_privado.hoy(v_zona);
  v_dia integer;
  v_was boolean := false; v_exit date; v_base date; v_target date;
begin
  if tg_op = 'UPDATE' then
    if (new.cortesia, new.cortesia_hasta) is not distinct from (old.cortesia, old.cortesia_hasta) then
      if old.pagado_propio is not null and new.pagado_hasta is distinct from old.pagado_hasta then
        new.pagado_propio := old.pagado_propio + (new.pagado_hasta - old.pagado_hasta);
      end if;
      return new;
    end if;
    v_was := old.cortesia and (old.cortesia_hasta is null or old.cortesia_hasta >= v_hoy);
    v_base := case when old.pagado_propio is not null and new.pagado_hasta = old.pagado_hasta
                   then old.pagado_propio else new.pagado_hasta end;
  else
    v_base := new.pagado_hasta;
  end if;
  if new.cortesia and (tg_op = 'INSERT' or not old.cortesia) then new.prueba := false; end if;
  if not new.cortesia then
    if v_was then v_exit := v_hoy; end if;
  elsif new.cortesia_hasta is not null and (v_was or new.cortesia_hasta >= v_hoy) then
    v_exit := greatest(new.cortesia_hasta + 1, v_hoy);
  end if;
  if v_exit is not null then
    select coalesce((select p.dia_salida_cortesia from cobros_privado.plan_vigente(new.cuenta, new.plan_codigo, v_exit) p), 5) into v_dia;
    v_target := greatest(v_base, cobros_privado.primer_vencimiento_cortesia(v_exit, v_dia) - 1);
  elsif new.cortesia and new.cortesia_hasta is null then
    v_target := v_base;
  else
    new.pagado_propio := null;       -- una cortesía que ya había terminado antes de hoy: sus días ya corrieron
    return new;
  end if;
  new.pagado_hasta := v_target;
  new.pagado_propio := case when v_target > v_base then v_base end;
  return new;
end $$;

create trigger abonos_salida_cortesia before insert or update of cortesia, cortesia_hasta, pagado_hasta on cobros.abonos
  for each row execute function cobros_privado.salida_cortesia();
create trigger abonos_cambios after insert or update on cobros.abonos
  for each row execute function cobros_privado.registrar_cambio();
create trigger planes_cambios after insert or update on cobros.planes
  for each row execute function cobros_privado.registrar_cambio();
create trigger abonos_gancho after update on cobros.abonos
  for each row execute function cobros_privado.avisar_cambio_abono();

-- ---------------------------------------------------------------- internas que usa aplicar_pago (002)
-- Abre la revisión de un pago por un motivo (una sola vez por pago y motivo).
create or replace function cobros_privado.abrir_revision(p_pago cobros.pagos, p_motivo text, p_mp_ref text,
  p_monto numeric, p_moneda text) returns void
language sql security definer set search_path = '' as $$
  insert into cobros.revisiones (pago_id, motivo, mp_ref, monto, moneda)
  values (p_pago.id, left(p_motivo, 40), left(p_mp_ref, 80), p_monto, left(p_moneda, 3))
  on conflict (pago_id, motivo) do nothing
$$;

-- Acredita un pago pendiente de un abono (p_pago ya trae aprobado_en). Devuelve el período {"desde", "hasta"}.
-- El primer pago termina la prueba; un pago creado después de pedir la baja la anula.
create or replace function cobros_privado.acreditar_abono(p_pago cobros.pagos) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  a cobros.abonos; pl cobros.planes; v_zona text; v_hoy date; v_creado date; v_aprob date; v_desde date; v_hasta date;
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
  v_aprob := least(v_hoy, greatest(v_creado, coalesce((p_pago.aprobado_en at time zone v_zona)::date, v_hoy)));
  v_desde := greatest(a.pagado_hasta + 1, v_aprob);
  v_hasta := cobros_privado.periodo_hasta(v_desde, coalesce(pl.duracion, 30), coalesce(pl.duracion_en, 'dias'));
  update cobros.abonos set pagado_hasta = v_hasta, prueba = false,
         baja_pedida_en = case when baja_pedida_en is not null and p_pago.creado_en > baja_pedida_en then null else baja_pedida_en end,
         actualizado_en = now()
  where id = a.id;
  return jsonb_build_object('desde', v_desde, 'hasta', v_hasta);
end $$;

-- Devolución o contracargo de un pago aprobado de un abono: se restan los días de ese pago que quedan desde hoy, y los
-- pagos aprobados que venían después corren su período los mismos días.
create or replace function cobros_privado.restar_dias_abono(p_pago cobros.pagos) returns void
language plpgsql security definer set search_path = '' as $$
declare a cobros.abonos; v_hoy date; v_quitar integer;
begin
  if p_pago.abono_id is null or p_pago.periodo_hasta is null then return; end if;
  select x.* into a from cobros.abonos x where x.id = p_pago.abono_id for update;
  v_hoy := cobros_privado.hoy(cobros_privado.zona_de(a.cuenta, a.plan_codigo));
  v_quitar := greatest(0, p_pago.periodo_hasta - greatest(p_pago.periodo_desde, v_hoy) + 1);
  if v_quitar > 0 then
    update cobros.abonos set pagado_hasta = pagado_hasta - v_quitar, actualizado_en = now() where id = a.id;
    update cobros.pagos set periodo_desde = periodo_desde - v_quitar, periodo_hasta = periodo_hasta - v_quitar
    where abono_id = a.id and id <> p_pago.id and estado = 'aprobado'
      and periodo_desde is not null and periodo_desde > p_pago.periodo_hasta;
  end if;
end $$;

-- ¿El pendiente se reemplaza? Se reusa solo con el precio vigente y, si ya tiene página, con más de 2 h de vida.
create or replace function cobros_privado.reemplaza_pendiente(p_pago cobros.pagos, p_precio numeric) returns boolean
language sql stable security definer set search_path = '' as $$
  select not coalesce(
    p_pago.monto = p_precio
      and ((p_pago.pagina_url is null and p_pago.mp_order_id is null) or p_pago.pagina_vence_en > now() + interval '2 hours'),
    false)
$$;

-- ---------------------------------------------------------------- para las funciones de la app
-- Crea el abono de un pagador con el plan vigente (con sus días de prueba). Uno por pagador y cuenta.
create or replace function cobros_privado.crear_abono(p_cuenta text, p_plan_codigo text, p_pagador uuid, p_objeto uuid default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare pl cobros.planes; v_hoy date := cobros_privado.hoy(cobros_privado.zona_de(p_cuenta, p_plan_codigo)); v_id uuid;
begin
  pl := cobros_privado.plan_vigente(p_cuenta, p_plan_codigo, v_hoy);
  if pl.id is null then raise exception 'sin_plan'; end if;
  begin
    insert into cobros.abonos (cuenta, plan_codigo, pagador_id, objeto_id, pagado_hasta, prueba)
    select p_cuenta, p_plan_codigo, p_pagador, p_objeto, k.pagado_hasta, k.prueba
    from cobros.calcular_prueba(v_hoy, pl.prueba_dias) k
    returning id into v_id;
  exception when unique_violation then raise exception 'ya_tiene_abono';
  end;
  return v_id;
end $$;

create or replace function cobros_privado.poner_cortesia(p_abono uuid, p_hasta date default null) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update cobros.abonos set cortesia = true, cortesia_hasta = p_hasta, actualizado_en = now() where id = p_abono;
  if not found then raise exception 'abono_inexistente'; end if;
end $$;

create or replace function cobros_privado.quitar_cortesia(p_abono uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update cobros.abonos set cortesia = false, cortesia_hasta = null, actualizado_en = now() where id = p_abono;
  if not found then raise exception 'abono_inexistente'; end if;
end $$;

-- Baja sin renovación: el corte pasa a ser el día del vencimiento. Solo al día y fuera de la cortesía. Idempotente.
create or replace function cobros_privado.pedir_baja(p_abono uuid) returns table (pagado_hasta date, ya boolean)
language plpgsql security definer set search_path = '' as $$
declare a cobros.abonos; v_hoy date;
begin
  select x.* into a from cobros.abonos x where x.id = p_abono for update;
  if a.id is null then raise exception 'abono_inexistente'; end if;
  v_hoy := cobros_privado.hoy(cobros_privado.zona_de(a.cuenta, a.plan_codigo));
  if a.cortesia and (a.cortesia_hasta is null or a.cortesia_hasta >= v_hoy) then raise exception 'cortesia'; end if;
  if v_hoy > a.pagado_hasta then raise exception 'no_al_dia'; end if;
  if a.baja_pedida_en is not null then return query select a.pagado_hasta, true; return; end if;
  update cobros.abonos set baja_pedida_en = now(), actualizado_en = now() where id = a.id;
  return query select a.pagado_hasta, false;
end $$;

-- ---------------------------------------------------------------- para quien paga (y el servidor)
-- Con sesión: el abono propio en esa cuenta (p_pagador se ignora si es de otro: no devuelve nada). Con el servidor
-- (service_role en el pase Y en el rol de la conexión): el del pagador que pida. Sin sesión: nada. El estado se calcula al leer (nada se guarda).
-- Sesión viva: con el pase de una sesión que ya se cerró (salió o cambió la clave en otro aparato) o que venció,
-- responde 'sin_sesion' aunque el pase no haya vencido. Es la condición de Supabase Auth (auth.sessions), no de una app.
create or replace function cobros.estado_de_mi_abono(p_cuenta text, p_pagador uuid default null)
returns table (abono_id uuid, plan_codigo text, plan_nombre text, precio numeric, moneda text, pagado_hasta date,
               vence date, cortesia boolean, cortesia_hasta date, prueba boolean, baja_pedida boolean, estado text,
               corte date, pagar_desde date, puede_pagar boolean, hoy date)
language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := (select auth.uid()); v_quien uuid;
begin
  if v_uid is not null then
    if not exists (select 1 from auth.sessions s
                   where s.id = nullif((select auth.jwt()) ->> 'session_id', '')::uuid
                     and s.user_id = v_uid and (s.not_after is null or s.not_after > now())) then
      raise exception 'sin_sesion';
    end if;
    if p_pagador is not null and p_pagador <> v_uid then return; end if;
    v_quien := v_uid;
  elsif (select auth.role()) = 'service_role' and current_setting('role', true) = 'service_role' then
    v_quien := p_pagador;
  else
    return;
  end if;
  if v_quien is null then return; end if;
  return query
  select a.id, a.plan_codigo, pl.nombre, pl.precio, pl.moneda, a.pagado_hasta, a.pagado_hasta + 1, a.cortesia,
         a.cortesia_hasta, a.prueba, a.baja_pedida_en is not null, k.estado, k.corte,
         case when k.estado = 'cortesia' then null else a.pagado_hasta + 1 - coalesce(pl.ventana_dias, 7) end,
         k.estado <> 'cortesia' and h.d >= a.pagado_hasta + 1 - coalesce(pl.ventana_dias, 7),
         h.d
  from cobros.abonos a
  cross join lateral (select cobros_privado.hoy(cobros_privado.zona_de(a.cuenta, a.plan_codigo)) as d) h
  left join lateral (select x.* from cobros_privado.plan_vigente(a.cuenta, a.plan_codigo, h.d) x) pl on true
  cross join lateral cobros.calcular_corte(a.pagado_hasta, a.cortesia, a.cortesia_hasta, h.d, a.baja_pedida_en is not null,
                                           a.prueba, coalesce(pl.gracia_dias, 5), coalesce(pl.gracia_habiles, true)) k
  where a.cuenta = p_cuenta and a.pagador_id = v_quien;
end $$;

-- ---------------------------------------------------------------- solo el servidor
-- Abre (o reusa) el cobro puntual del abono con el precio vigente. Errores: abono_inexistente, cortesia, sin_precio,
-- todavia_no. Si reemplaza un pendiente con order, devuelve su número para que el servidor la cancele.
create or replace function cobros.abrir_pago_de_abono(p_abono uuid)
returns table (pago_id uuid, monto numeric, moneda text, plan_codigo text, plan_nombre text, pagina_url text,
               reusado boolean, reemplazado_mp_order_id text, horas_pagina integer)
language plpgsql security definer set search_path = '' as $$
declare a cobros.abonos; pl cobros.planes; g cobros.pagos; v_hoy date; v_reemplazado text;
begin
  select x.* into a from cobros.abonos x where x.id = p_abono for update;
  if a.id is null then raise exception 'abono_inexistente'; end if;
  v_hoy := cobros_privado.hoy(cobros_privado.zona_de(a.cuenta, a.plan_codigo));
  if a.cortesia and (a.cortesia_hasta is null or a.cortesia_hasta >= v_hoy) then raise exception 'cortesia'; end if;
  pl := cobros_privado.plan_vigente(a.cuenta, a.plan_codigo, v_hoy);
  if pl.id is null then raise exception 'sin_precio'; end if;
  if v_hoy < a.pagado_hasta + 1 - pl.ventana_dias then raise exception 'todavia_no'; end if;
  select x.* into g from cobros.pagos x where x.abono_id = a.id and x.estado = 'pendiente' and x.forma = 'puntual' for update;
  if g.id is not null then
    if not cobros_privado.reemplaza_pendiente(g, pl.precio) then
      return query select g.id, g.monto, g.moneda, g.plan_codigo, pl.nombre, g.pagina_url, true, null::text, pl.horas_pagina;
      return;
    end if;
    update cobros.pagos set estado = 'vencido', actualizado_en = now() where id = g.id;
    v_reemplazado := g.mp_order_id;
  end if;
  insert into cobros.pagos (cuenta, abono_id, plan_codigo, pagador_id, concepto, forma, monto, moneda)
  values (a.cuenta, a.id, pl.codigo, a.pagador_id, pl.nombre, 'puntual', pl.precio, pl.moneda) returning * into g;
  return query select g.id, g.monto, g.moneda, g.plan_codigo, pl.nombre, null::text, false, v_reemplazado, pl.horas_pagina;
end $$;

-- El pendiente con order que abrir_pago_de_abono reemplazaría ahora (o nada); el servidor lo consulta antes. Solo lee.
create or replace function cobros.pendiente_a_reemplazar(p_abono uuid) returns table (pago_id uuid, mp_order_id text)
language plpgsql stable security definer set search_path = '' as $$
declare a cobros.abonos; pl cobros.planes; g cobros.pagos; v_hoy date;
begin
  select x.* into a from cobros.abonos x where x.id = p_abono;
  if a.id is null then return; end if;
  v_hoy := cobros_privado.hoy(cobros_privado.zona_de(a.cuenta, a.plan_codigo));
  if a.cortesia and (a.cortesia_hasta is null or a.cortesia_hasta >= v_hoy) then return; end if;
  pl := cobros_privado.plan_vigente(a.cuenta, a.plan_codigo, v_hoy);
  if pl.id is null or v_hoy < a.pagado_hasta + 1 - pl.ventana_dias then return; end if;
  select x.* into g from cobros.pagos x where x.abono_id = a.id and x.estado = 'pendiente' and x.forma = 'puntual';
  if g.id is not null and g.mp_order_id is not null and cobros_privado.reemplaza_pendiente(g, pl.precio) then
    return query select g.id, g.mp_order_id;
  end if;
end $$;

-- Pendientes con order de un plan cuyo monto ya no es el precio vigente (después de cambiar un precio). Solo lee.
create or replace function cobros.pendientes_con_otro_precio(p_cuenta text, p_plan_codigo text)
returns table (pago_id uuid, mp_order_id text)
language sql stable security definer set search_path = '' as $$
  select g.id, g.mp_order_id
  from cobros.pagos g
  cross join lateral cobros_privado.plan_vigente(g.cuenta, g.plan_codigo,
                                                 cobros_privado.hoy(cobros_privado.zona_de(g.cuenta, g.plan_codigo))) pl
  where g.cuenta = p_cuenta and g.plan_codigo = p_plan_codigo and g.abono_id is not null and g.estado = 'pendiente'
    and g.mp_order_id is not null and pl.id is not null and g.monto <> pl.precio
$$;

-- Vence un pendiente con el precio viejo (el servidor ya lo consultó y lo canceló en Mercado Pago). Devuelve si lo venció.
create or replace function cobros.vencer_pendiente_otro_precio(p_pago uuid) returns boolean
language plpgsql security definer set search_path = '' as $$
declare g cobros.pagos; pl cobros.planes;
begin
  select x.* into g from cobros.pagos x where x.id = p_pago for update;
  if g.id is null or g.estado <> 'pendiente' or g.abono_id is null then return false; end if;
  pl := cobros_privado.plan_vigente(g.cuenta, g.plan_codigo, cobros_privado.hoy(cobros_privado.zona_de(g.cuenta, g.plan_codigo)));
  if pl.id is null or g.monto = pl.precio then return false; end if;
  update cobros.pagos set estado = 'vencido', actualizado_en = now() where id = g.id;
  insert into cobros.historial (pago_id, cuenta, estado, origen, mp_order_id, resultado, detalle)
  values (null, g.cuenta, 'vencido', 'interno', g.mp_order_id, 'vencido_por_precio',
          jsonb_build_object('pago', g.id, 'monto', g.monto, 'precio', pl.precio));
  return true;
end $$;

-- Reclama las revisiones sin avisar (cada una una vez; un reclamo sin confirmar se vuelve a reclamar a los 15 min).
create or replace function cobros.reclamar_revisiones(p_limite integer default 20)
returns table (revision_id uuid, pago_id uuid, pagador_id uuid, cuenta text, motivo text, mp_ref text, monto numeric,
               moneda text, monto_pago numeric, pago_creado_en timestamptz, creada_en timestamptz)
language sql security definer set search_path = '' as $$
  with c as (
    select r.id from cobros.revisiones r
    where r.avisada_en is null and (r.reclamada_en is null or r.reclamada_en < now() - interval '15 minutes')
    order by r.creado_en
    limit greatest(1, least(coalesce(p_limite, 20), 100))
    for update skip locked
  ), u as (
    update cobros.revisiones r set reclamada_en = now() from c where r.id = c.id
    returning r.id, r.pago_id, r.motivo, r.mp_ref, r.monto, r.moneda, r.creado_en
  )
  select u.id, u.pago_id, g.pagador_id, g.cuenta, u.motivo, coalesce(u.mp_ref, g.mp_order_id), u.monto, u.moneda,
         g.monto, g.creado_en, u.creado_en
  from u join cobros.pagos g on g.id = u.pago_id
$$;

create or replace function cobros.confirmar_revision(p_revision uuid) returns void
language sql security definer set search_path = '' as $$
  update cobros.revisiones set avisada_en = now() where id = p_revision and avisada_en is null
$$;

create or replace function cobros.soltar_revision(p_revision uuid) returns void
language sql security definer set search_path = '' as $$
  update cobros.revisiones set reclamada_en = null where id = p_revision and avisada_en is null
$$;

-- Completa el "pagado hasta" propio de abonos en cortesía con fecha que no lo tienen (con el último cambio guardado sin
-- cortesía, o el del alta). Idempotente. Devuelve cuántos completó.
create or replace function cobros.completar_base_cortesia() returns integer
language plpgsql security definer set search_path = '' as $$
declare n integer;
begin
  with propio as (
    select a.id,
           (select (k.despues->>'pagado_hasta')::date from cobros.cambios k
            where k.tabla = 'abonos' and k.fila_id = a.id
              and (k.que = 'insert' or coalesce((k.despues->>'cortesia')::boolean, false) = false)
            order by k.creado_en desc, k.id desc limit 1) as pagado
    from cobros.abonos a
    where a.cortesia and a.cortesia_hasta is not null and a.pagado_propio is null)
  update cobros.abonos a set pagado_propio = p.pagado
  from propio p where a.id = p.id and p.pagado is not null and p.pagado < a.pagado_hasta;
  get diagnostics n = row_count;
  return n;
end $$;

-- Alta o cambio de estado del débito automático de un abono (comprueba que el abono es de esa cuenta; sin gancho).
create or replace function cobros.registrar_debito_de_abono(p_cuenta text, p_abono uuid, p_mp_suscripcion_id text,
  p_monto numeric, p_estado text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare a cobros.abonos; pl cobros.planes; v_id uuid;
begin
  select x.* into a from cobros.abonos x where x.id = p_abono and x.cuenta = p_cuenta;
  if a.id is null then raise exception 'abono_inexistente'; end if;
  if exists (select 1 from cobros.debitos x where x.mp_suscripcion_id = p_mp_suscripcion_id
             and (x.cuenta <> p_cuenta or x.abono_id is distinct from p_abono)) then
    raise exception 'cuenta_distinta';
  end if;
  update cobros.debitos set estado = p_estado, monto = p_monto, baja_en = case when p_estado = 'cancelado' then now() end
  where mp_suscripcion_id = p_mp_suscripcion_id returning id into v_id;
  if v_id is not null then return v_id; end if;
  pl := cobros_privado.plan_vigente(a.cuenta, a.plan_codigo, cobros_privado.hoy(cobros_privado.zona_de(a.cuenta, a.plan_codigo)));
  insert into cobros.debitos (cuenta, abono_id, pagador_id, concepto, moneda, mp_suscripcion_id, estado, monto)
  values (a.cuenta, a.id, a.pagador_id, coalesce(pl.nombre, a.plan_codigo), coalesce(pl.moneda, 'ARS'),
          p_mp_suscripcion_id, p_estado, p_monto)
  returning id into v_id;
  return v_id;
end $$;
