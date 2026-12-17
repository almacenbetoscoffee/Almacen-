-- =========================================================================
-- 11 · Bodega de cada sucursal: stock objetivo + salida por turno
--
-- Cómo funciona:
--   · El administrador define en el panel el STOCK OBJETIVO de cada producto
--     para la bodega de cada sucursal (objetivos_sucursal).
--   · Al INICIO de cada turno (7 am y 3 pm) el encargado registra en la app
--     de Pedidos lo que saca de la bodega a la barra, una sola vez
--     (branch_salida_turno). Lo que sobra se queda en la barra.
--   · Al recibir un pedido del almacén, se suma a la bodega
--     (branch_receive_order, ya existente).
--   · La app arma el pedido sola: objetivo − bodega − lo que ya va en camino,
--     y el encargado solo lo revisa y lo envía.
--
-- Usa las tablas que ya existen: branch_stock y branch_stock_events.
-- Correr una sola vez en Supabase → SQL Editor. Se puede volver a correr.
-- =========================================================================

-- ---------- Stock objetivo por sucursal (lo define el administrador) ----------
create table if not exists public.objetivos_sucursal (
  sucursal       text   not null,
  producto_id    bigint not null references public.productos(id) on delete cascade,
  objetivo       integer not null check (objetivo between 1 and 1000000),
  actualizado_en timestamptz not null default now(),
  primary key (sucursal, producto_id)
);

alter table public.objetivos_sucursal enable row level security;

drop policy if exists administrator_all on public.objetivos_sucursal;
create policy administrator_all on public.objetivos_sucursal
  for all to authenticated
  using ((select public.app_role()) = 'admin')
  with check ((select public.app_role()) = 'admin');

drop policy if exists branch_objetivos_read on public.objetivos_sucursal;
create policy branch_objetivos_read on public.objetivos_sucursal
  for select to authenticated
  using (sucursal = (select public.app_branch()));

revoke all on public.objetivos_sucursal from anon;
grant select, insert, update, delete on public.objetivos_sucursal to authenticated;

-- ---------- Salidas de turno (historial, para prellenar la lista) ----------
create table if not exists public.salidas_turno (
  ref        text primary key check (length(ref) between 8 and 80),
  sucursal   text not null,
  turno      text not null check (turno in ('matutino','vespertino')),
  fecha      date not null,
  items      jsonb not null,           -- [{productoId, cantidad, habia}]
  creado_por uuid default auth.uid(),
  creado_en  timestamptz not null default now()
);
create index if not exists salidas_turno_sucursal_idx
  on public.salidas_turno (sucursal, turno, creado_en desc);

alter table public.salidas_turno enable row level security;

drop policy if exists salidas_turno_read on public.salidas_turno;
create policy salidas_turno_read on public.salidas_turno
  for select to authenticated
  using (sucursal = (select public.app_branch()) or (select public.app_role()) = 'admin');

revoke all on public.salidas_turno from anon;
grant select on public.salidas_turno to authenticated;   -- se escribe solo con la función

-- ---------- Registrar la salida de un turno (sucursal) ----------
-- Todo o nada. La misma referencia no se registra dos veces (mala señal).
-- Si sacaron más de lo que el sistema creía que había, la bodega queda en 0
-- y se anota la diferencia ("descuadre") para que el panel la muestre:
-- no se le bloquea el turno a nadie por un conteo viejo.
create or replace function public.branch_salida_turno(
  p_ref   text,
  p_turno text,
  p_items jsonb,
  p_fecha date default current_date
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  b          text;
  it         jsonb;
  v_prod     bigint;
  v_cant     integer;
  v_fila     public.branch_stock%rowtype;
  v_nueva    integer;
  v_nombre   text;
  guardados  jsonb := '[]'::jsonb;
  descuadres jsonb := '[]'::jsonb;
  faltan     text[] := '{}';
begin
  b := public.app_branch();
  if b is null then raise exception 'Cuenta de sucursal no autorizada'; end if;
  if p_ref is null or length(p_ref) not between 8 and 80 then raise exception 'Referencia no válida'; end if;
  if p_turno is null or p_turno not in ('matutino','vespertino') then raise exception 'Elige el turno'; end if;
  if coalesce(jsonb_typeof(p_items), '') <> 'array' then raise exception 'Lista de productos no válida'; end if;

  if exists (select 1 from public.salidas_turno where ref = p_ref) then
    return jsonb_build_object('ya_estaba', true);
  end if;

  -- Validar todo antes de mover nada.
  for it in select value from jsonb_array_elements(p_items) as x(value) loop
    if (it->>'productoId') !~ '^[0-9]+$' or (it->>'cantidad') !~ '^[0-9]+$' then
      raise exception 'Cantidad no válida en la lista';
    end if;
    if (it->>'cantidad')::bigint > 1000000 then raise exception 'Cantidad demasiado grande'; end if;
    v_prod := (it->>'productoId')::bigint;
    if (it->>'cantidad')::integer > 0 and not exists (
      select 1 from public.branch_stock s
      where s.branch = b and s.product_id = v_prod and s.initialized) then
      select nombre into v_nombre from public.productos where id = v_prod;
      faltan := faltan || coalesce(v_nombre, 'Producto ' || v_prod);
    end if;
  end loop;
  if array_length(faltan, 1) > 0 then
    raise exception 'Primero registra el inventario inicial de: %', array_to_string(faltan, ', ');
  end if;

  -- Bloquear en orden de producto para evitar bloqueos cruzados.
  for it in select value from jsonb_array_elements(p_items) as x(value)
            order by (value->>'productoId')::bigint loop
    v_prod := (it->>'productoId')::bigint;
    v_cant := (it->>'cantidad')::integer;
    if v_cant = 0 then continue; end if;

    select * into v_fila from public.branch_stock
    where branch = b and product_id = v_prod for update;

    v_nueva := greatest(0, v_fila.qty - v_cant);
    update public.branch_stock set qty = v_nueva, updated_at = now()
    where branch = b and product_id = v_prod;

    insert into public.branch_stock_events (branch, product_id, event_type, delta, qty_after, reason, actor_id)
    values (b, v_prod, 'exit', v_nueva - v_fila.qty, v_nueva,
            left('Salida turno ' || p_turno ||
                 case when v_cant > v_fila.qty
                      then ' (registraron ' || v_cant || ', el sistema tenía ' || v_fila.qty || ')'
                      else '' end, 200),
            auth.uid());

    guardados := guardados || jsonb_build_array(jsonb_build_object(
      'productoId', v_prod, 'cantidad', v_cant, 'habia', v_fila.qty));
    if v_cant > v_fila.qty then
      select nombre into v_nombre from public.productos where id = v_prod;
      descuadres := descuadres || jsonb_build_array(jsonb_build_object(
        'productoId', v_prod, 'nombre', v_nombre, 'registrado', v_cant, 'habia', v_fila.qty));
    end if;
  end loop;

  insert into public.salidas_turno (ref, sucursal, turno, fecha, items)
  values (p_ref, b, p_turno, coalesce(p_fecha, current_date), guardados);

  return jsonb_build_object('ya_estaba', false, 'productos', jsonb_array_length(guardados), 'descuadres', descuadres);
end
$$;

revoke all on function public.branch_salida_turno(text, text, jsonb, date) from public, anon;
grant execute on function public.branch_salida_turno(text, text, jsonb, date) to authenticated;

notify pgrst, 'reload schema';
