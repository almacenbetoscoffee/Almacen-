-- =========================================================================
-- 13 · Candado contra movimientos duplicados en el panel
--
-- El panel ahora registra sus movimientos a mano (consola, entradas,
-- salidas, pedidos al proveedor y lo que recibí) con la misma función
-- segura que el escáner: almacen_registrar_movimiento() del archivo 09.
--
-- Este archivo solo la amplía para aceptar también 'pedido' y 'recibo'.
-- Todo lo demás queda igual:
--   · Solo el administrador puede usarla.
--   · Cada registro lleva una referencia única: si por mala señal llega
--     dos veces, el segundo no hace nada (no se duplica).
--   · Una salida no puede ser mayor al stock del almacén.
--
-- Necesita que antes se haya corrido 09-escaner-codigos-de-barras.sql.
-- Correr en Supabase → SQL Editor. Se puede volver a correr.
-- =========================================================================

create or replace function public.almacen_registrar_movimiento(
  p_ref         text,
  p_tipo        text,
  p_producto_id bigint,
  p_cantidad    integer,
  p_fecha       date default current_date,
  p_sucursal    text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_nombre text;
  v_stock  numeric;
  v_id     bigint;
  v_previo public.movimiento_lotes%rowtype;
begin
  if public.app_role() is distinct from 'admin' then
    raise exception 'Solo el administrador puede registrar movimientos del almacén';
  end if;
  if p_ref is null or length(p_ref) not between 8 and 80 then
    raise exception 'Referencia de registro no válida';
  end if;
  if p_tipo is null or p_tipo not in ('entrada','salida','consola','pedido','recibo') then
    raise exception 'Tipo de movimiento no válido: %', p_tipo;
  end if;
  if p_cantidad is null or p_cantidad < 1 or p_cantidad > 1000000 then
    raise exception 'La cantidad debe ser entre 1 y 1000000';
  end if;
  if p_tipo = 'consola' and coalesce(trim(p_sucursal), '') = '' then
    raise exception 'Elige la sucursal';
  end if;

  -- Mismo candado que admin_cambiar_estado_pedido: dos registros al mismo
  -- tiempo no pueden usar el mismo stock.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('admin_stock_central'));

  -- ¿Ya llegó este mismo registro antes? (reintento por mala señal)
  select * into v_previo from public.movimiento_lotes where ref = p_ref;
  if found then
    return jsonb_build_object('id', v_previo.movimiento_id, 'ya_estaba', true);
  end if;

  select nombre into v_nombre from public.productos where id = p_producto_id and activo;
  if not found then raise exception 'Producto no encontrado o archivado'; end if;

  if p_tipo = 'salida' then
    select coalesce(sum(case when m.tipo = 'entrada' then m.cantidad::numeric
                             when m.tipo = 'salida'  then -m.cantidad::numeric
                             else 0 end), 0)
      into v_stock
    from public.movimientos m
    where m.producto_id = p_producto_id;
    if v_stock < p_cantidad then
      raise exception 'Solo hay % de % en stock', greatest(0, floor(v_stock)), v_nombre;
    end if;
  end if;

  -- %L deja que Postgres convierta al tipo real de cada columna.
  execute format(
    'insert into public.movimientos (tipo, producto_id, cantidad, fecha, sucursal) values (%L, %L, %L, %L, %L) returning id',
    p_tipo, p_producto_id, p_cantidad, p_fecha::text,
    case when p_tipo = 'consola' then nullif(trim(p_sucursal), '') end)
  into v_id;

  insert into public.movimiento_lotes (ref, movimiento_id) values (p_ref, v_id);
  return jsonb_build_object('id', v_id, 'ya_estaba', false);
end
$$;

revoke all on function public.almacen_registrar_movimiento(text, text, bigint, integer, date, text) from public, anon;
grant execute on function public.almacen_registrar_movimiento(text, text, bigint, integer, date, text) to authenticated;

notify pgrst, 'reload schema';

select 'instalado: 13-candado-movimientos-panel' as resultado;
