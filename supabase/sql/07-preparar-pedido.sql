-- =========================================================================
-- 07 · Preparar / revertir pedidos de sucursal en UNA sola transacción
--
-- Reemplaza lo que antes hacía index.html desde el navegador en varios pasos
-- sueltos (cambiar estado → registrar salidas una por una → guardar lo
-- entregado). Si algo falla a la mitad, ahora no se aplica nada.
--
-- Además:
--  · Solo el administrador puede llamarla.
--  · Un candado evita que dos preparaciones al mismo tiempo entreguen el
--    mismo stock dos veces.
--  · Si la sucursal ya recibió el pedido, el trigger existente
--    branch_guard_received_order impide revertirlo y se deshace todo.
--
-- Correr una sola vez en Supabase → SQL Editor. Se puede volver a correr
-- sin problema (create or replace).
-- =========================================================================

create or replace function public.admin_cambiar_estado_pedido(
  p_order_id text,
  p_estado   text,
  p_fecha    date default current_date
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  o          public.pedidos_sucursales%rowtype;
  it         jsonb;
  nuevos     jsonb := '[]'::jsonb;
  v_prod     bigint;
  v_cant     integer;
  v_disp     numeric;
  v_entr     integer;
  ajustados  integer := 0;
  sin_stock  integer := 0;
  omitidos   integer := 0;
begin
  if public.app_role() is distinct from 'admin' then
    raise exception 'Solo el administrador puede cambiar el estado de un pedido';
  end if;
  if p_estado is null or p_estado not in ('Pendiente','Preparado') then
    raise exception 'Estado no válido: %', p_estado;
  end if;

  -- Serializa todo lo que mueve el stock central desde esta función.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('admin_stock_central'));

  select * into o from public.pedidos_sucursales
  where id::text = p_order_id
  for update;
  if not found then raise exception 'Pedido no encontrado'; end if;

  if o.estado = p_estado then
    return jsonb_build_object('sin_cambio', true, 'ajustados', 0, 'sin_stock', 0, 'omitidos', 0);
  end if;
  if coalesce(jsonb_typeof(o.items::jsonb), '') <> 'array' then
    raise exception 'El pedido no tiene productos válidos';
  end if;

  if p_estado = 'Preparado' then
    -- Entrega solo lo que hay (nunca deja el stock negativo) y anota en cada
    -- renglón disponible / entregado / faltante, igual que lo hacía la app.
    for it in select value from jsonb_array_elements(o.items::jsonb) as x(value) loop
      v_cant := case when (it->>'cantidad') ~ '^[0-9]+$' then (it->>'cantidad')::integer else 0 end;
      v_prod := case when (it->>'productoId') ~ '^[0-9]+$' then (it->>'productoId')::bigint end;

      if v_prod is null or not exists (select 1 from public.productos where id = v_prod) then
        -- Sin catálogo no se puede saber el stock: se deja como lo pidieron.
        nuevos := nuevos || jsonb_build_array(
          it || jsonb_build_object('disponible', null, 'entregado', v_cant, 'faltante', 0));
        omitidos := omitidos + 1;
        continue;
      end if;

      -- Mismo cálculo que app_central_stock(): entradas − salidas. Incluye las
      -- salidas que esta misma transacción ya insertó (producto repetido).
      select greatest(0, coalesce(sum(case when m.tipo = 'entrada' then m.cantidad::numeric
                                           when m.tipo = 'salida'  then -m.cantidad::numeric
                                           else 0 end), 0))
        into v_disp
      from public.movimientos m
      where m.producto_id = v_prod;

      v_entr := least(v_cant, floor(v_disp))::integer;

      if v_entr > 0 then
        -- %L deja que Postgres convierta al tipo real de cada columna.
        execute format(
          'insert into public.movimientos (tipo, producto_id, cantidad, fecha, sucursal) values (%L, %L, %L, %L, %L)',
          'salida', v_prod, v_entr, p_fecha::text, nullif(o.sucursal, ''));
        ajustados := ajustados + 1;
      elsif v_cant > 0 then
        sin_stock := sin_stock + 1;
      end if;

      nuevos := nuevos || jsonb_build_array(
        it || jsonb_build_object('disponible', floor(v_disp), 'entregado', v_entr, 'faltante', v_cant - v_entr));
    end loop;

  elsif o.estado = 'Preparado' then
    -- Revertir: repone exactamente lo entregado (o lo pedido, si un pedido
    -- viejo no tiene esa anotación) y limpia las anotaciones.
    for it in select value from jsonb_array_elements(o.items::jsonb) as x(value) loop
      v_prod := case when (it->>'productoId') ~ '^[0-9]+$' then (it->>'productoId')::bigint end;
      v_cant := case
                  when (it->>'entregado') ~ '^[0-9]+$' then (it->>'entregado')::integer
                  when (it->>'cantidad')  ~ '^[0-9]+$' then (it->>'cantidad')::integer
                  else 0
                end;
      if v_prod is not null and v_cant > 0
         and exists (select 1 from public.productos where id = v_prod) then
        execute format(
          'insert into public.movimientos (tipo, producto_id, cantidad, fecha, sucursal) values (%L, %L, %L, %L, %L)',
          'entrada', v_prod, v_cant, p_fecha::text, nullif(o.sucursal, ''));
        ajustados := ajustados + 1;
      end if;
      nuevos := nuevos || jsonb_build_array(it - 'entregado' - 'disponible' - 'faltante');
    end loop;

  else
    nuevos := o.items::jsonb;
  end if;

  -- Si el pedido ya fue recibido por la sucursal, el trigger
  -- branch_guard_received_order lanza error aquí y se deshace TODO lo anterior.
  execute format(
    'update public.pedidos_sucursales set estado = %L, items = %L where id::text = %L',
    p_estado, nuevos::text, p_order_id);

  return jsonb_build_object('ajustados', ajustados, 'sin_stock', sin_stock, 'omitidos', omitidos);
end
$$;

revoke all on function public.admin_cambiar_estado_pedido(text, text, date) from public, anon;
grant execute on function public.admin_cambiar_estado_pedido(text, text, date) to authenticated;

-- Para que la API vea la función nueva de inmediato.
notify pgrst, 'reload schema';
