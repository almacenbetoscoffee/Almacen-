-- =========================================================================
-- 16 · Pedidos recibidos solos al día siguiente
--
-- Las sucursales casi nunca tocan "Recibido" y los pedidos se quedaban
-- "En camino" para siempre. Cada madrugada (4:07 a. m., hora del centro de
-- México) se dan por recibidos los pedidos PREPARADOS de días anteriores que
-- nadie confirmó:
--
-- · Igual que cuando la sucursal toca "Recibido": suma a su bodega lo que el
--   almacén ENTREGÓ y lo deja anotado ("Recibido automático").
-- · Solo suma en productos que la sucursal ya contó (bodega iniciada). Así no
--   se salta el conteo inicial de las sucursales que todavía no empiezan.
-- · Los pedidos de hoy no se tocan: la sucursal todavía puede recibirlos.
--
-- Correr una sola vez en Supabase → SQL Editor. Se puede volver a correr.
-- =========================================================================

create or replace function public.recibir_pedidos_automatico()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  hoy      date := (now() at time zone 'America/Mexico_City')::date;
  quien    uuid;
  o        record;
  it       jsonb;
  actual   jsonb;
  prod_id  bigint;
  cant     integer;
  previo   public.branch_stock%rowtype;
  pedidos  integer := 0;
  sumados  integer := 0;
begin
  select a.user_id into quien from public.app_accounts a
   where a.role = 'admin' and a.active order by a.user_id limit 1;
  if quien is null then
    select r.received_by into quien from public.branch_receipts r order by r.received_at limit 1;
  end if;
  if quien is null then return jsonb_build_object('error', 'sin cuenta de administrador'); end if;

  for o in
    select p.id, p.sucursal, p.items from public.pedidos_sucursales p
     where p.estado = 'Preparado' and p.fecha < hoy and coalesce(p.sucursal, '') <> ''
       and not exists (select 1 from public.branch_receipts r where r.order_id = p.id::text)
     order by p.creado_en
     for update of p skip locked
  loop
    -- Lo que realmente se entregó; si falta el dato, lo pedido.
    actual := '[]'::jsonb;
    if jsonb_typeof(o.items::jsonb) = 'array' then
      for it in select value from jsonb_array_elements(o.items::jsonb) as x(value) loop
        if (it->>'productoId') !~ '^[0-9]+$' then continue; end if;
        cant := case when (it->>'entregado') ~ '^[0-9]+$' then (it->>'entregado')::integer
                     when (it->>'cantidad') ~ '^[0-9]+$' then (it->>'cantidad')::integer
                     else 0 end;
        if cant > 1000000 then cant := 0; end if;
        actual := actual || jsonb_build_array(jsonb_build_object('productoId', (it->>'productoId')::bigint, 'cantidad', cant));
      end loop;
    end if;

    insert into public.branch_receipts (order_id, branch, received_by, items)
    values (o.id::text, o.sucursal, quien, actual)
    on conflict do nothing;
    if not found then continue; end if;
    pedidos := pedidos + 1;

    for it in select value from jsonb_array_elements(actual) as x(value) loop
      prod_id := (it->>'productoId')::bigint;
      cant := (it->>'cantidad')::integer;
      if cant <= 0 then continue; end if;
      select * into previo from public.branch_stock
       where branch = o.sucursal and product_id = prod_id and initialized
       for update;
      if not found then continue; end if;
      update public.branch_stock set qty = qty + cant, updated_at = now()
       where branch = o.sucursal and product_id = prod_id;
      insert into public.branch_stock_events (branch, product_id, event_type, delta, qty_after, reason, order_id, actor_id)
      values (o.sucursal, prod_id, 'receipt', cant, previo.qty + cant, 'Recibido automático', o.id::text, quien);
      sumados := sumados + 1;
    end loop;
  end loop;

  return jsonb_build_object('pedidos', pedidos, 'productos_sumados', sumados);
end
$$;

revoke all on function public.recibir_pedidos_automatico() from public, anon, authenticated;

-- Tarea diaria: 10:07 UTC = 4:07 a. m. en el centro de México.
do $$
begin
  perform cron.unschedule('recibir-pedidos-automatico');
exception when others then null;
end $$;
select cron.schedule('recibir-pedidos-automatico', '7 10 * * *', $job$select public.recibir_pedidos_automatico()$job$);
