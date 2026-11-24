-- =====================================================================================
-- Paquete de cobro con Mercado Pago · base · 003 · ganchos por defecto
-- Son las funciones que el paquete llama en momentos fijos. Vienen con un cuerpo seguro y sin efecto. La app las
-- reemplaza con "create or replace" y LA MISMA FIRMA (una prueba lo controla), en un archivo propio que corre después
-- de 005. Nadie las ejecuta directo: solo el paquete, desde sus funciones security definer.
-- =====================================================================================

-- Al aprobar un pago de un objeto (con el pago bloqueado, después de los controles del paquete y antes de guardarlo
-- aprobado; p_pago ya trae aprobado_en y mp_pago_id). Devuelve {"revisar": "<motivo>"} para dejarlo para revisar, o
-- {"desde": fecha, "hasta": fecha} con el período que abrió (o {} sin período).
create or replace function cobros_ganchos.al_aprobar(p_pago cobros.pagos) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  return '{}'::jsonb;
end $$;

-- Al rechazarse, devolverse o tener un contracargo un pago de un objeto (con la fila de antes del cambio).
create or replace function cobros_ganchos.al_cambiar(p_pago cobros.pagos, p_estado text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  return;
end $$;

-- Al dar de alta un débito de un objeto: si el objeto acepta débito, devuelve {"pagador": uuid, "concepto": texto}
-- (y si quiere, "moneda"). Vacío = no se aceptan débitos para ese objeto.
create or replace function cobros_ganchos.objeto_de_debito(p_cuenta text, p_objeto uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  return null;
end $$;

-- Una sola vez por cobro aprobado de un débito que no existe o que no tiene objeto ni abono (hay que devolverlo).
-- El rastro ya queda en cobros.historial.
create or replace function cobros_ganchos.cobro_huerfano(p_cuenta text, p_estado text, p_monto numeric,
  p_aprobado_en timestamptz, p_mp_pago_id text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  return;
end $$;

-- Después de anotar el resultado de una devolución (hecha, fallo_saldo o manual).
create or replace function cobros_ganchos.devolucion_resuelta(p_devolucion cobros.devoluciones, p_estado text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  return;
end $$;

-- Cuando un pedido a Mercado Pago llega a 10 intentos sin hacerse.
create or replace function cobros_ganchos.pedido_fallido(p_pedido cobros.pedidos_mp) returns void
language plpgsql security definer set search_path = '' as $$
begin
  return;
end $$;
