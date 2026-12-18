-- =========================================================================
-- 14 · Un solo pedido por sucursal y por día
--
-- Si una sucursal manda otro pedido el MISMO día y el primero todavía está
-- "Pendiente" (no lo has preparado), el nuevo no crea otro pedido: se junta
-- con el primero.
--   · Producto nuevo → se agrega.
--   · Producto que ya estaba → se queda la cantidad MAYOR de las dos.
--     (Así, si te reenvían todo el pedido con una cosa más, no se duplica.)
--   · Notas y nombre de quien pide se agregan si son distintos.
-- Si el primero ya está "Preparado", el nuevo se guarda como pedido aparte.
--
-- Correr en Supabase → SQL Editor. Se puede volver a correr.
-- =========================================================================

create or replace function public.pedido_unir_mismo_dia()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ref   text;
  v_prev  public.pedidos_sucursales%rowtype;
  v_items jsonb;
  v_nuevo jsonb;
  v_pos   int;
  v_clave text;
begin
  -- Solo pedidos de la app de sucursal (traen referencia) y pendientes.
  if new.items is null or jsonb_typeof(new.items) <> 'array' then return new; end if;
  v_ref := new.items -> 0 ->> 'pedidoRef';
  if v_ref is null or coalesce(new.estado, 'Pendiente') <> 'Pendiente' then return new; end if;

  -- Una sucursal solo puede juntar pedidos de su propia sucursal.
  -- Si no coincide, se sigue normal y las reglas de la tabla lo rechazan.
  if public.app_role() is distinct from 'admin'
     and new.sucursal is distinct from public.app_branch() then
    return new;
  end if;

  -- Dos pedidos al mismo tiempo de la misma sucursal: uno espera al otro.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtext('pedido-dia:' || coalesce(new.sucursal, '') || ':' || coalesce(new.fecha, current_date)::text));

  -- El mismo envío repetido (mala señal): se avisa como duplicado,
  -- y la app lo toma como "ya estaba enviado".
  if exists (select 1 from public.pedidos_sucursales p
             where p.sucursal = new.sucursal
               and p.items @> pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('pedidoRef', v_ref))) then
    raise exception 'duplicate key: este pedido ya estaba registrado' using errcode = '23505';
  end if;

  select * into v_prev
  from public.pedidos_sucursales p
  where p.sucursal = new.sucursal
    and p.fecha = coalesce(new.fecha, current_date)
    and p.estado = 'Pendiente'
    and not exists (select 1 from public.branch_receipts r where r.order_id = p.id::text)
  order by p.creado_en desc, p.id desc
  limit 1
  for update;
  if not found then return new; end if;

  v_items := coalesce(v_prev.items, '[]'::jsonb);
  for v_nuevo in select value from pg_catalog.jsonb_array_elements(new.items) loop
    v_clave := coalesce(v_nuevo ->> 'productoId', 'n:' || coalesce(v_nuevo ->> 'nombre', ''));
    v_pos := null;
    select (e.o - 1)::int into v_pos
    from pg_catalog.jsonb_array_elements(v_items) with ordinality as e(val, o)
    where coalesce(e.val ->> 'productoId', 'n:' || coalesce(e.val ->> 'nombre', '')) = v_clave
    limit 1;
    if v_pos is null then
      v_items := v_items || pg_catalog.jsonb_build_array(v_nuevo);
    else
      v_items := pg_catalog.jsonb_set(v_items, array[v_pos::text, 'cantidad'],
        pg_catalog.to_jsonb(greatest(
          coalesce((v_items -> v_pos ->> 'cantidad')::numeric, 0),
          coalesce((v_nuevo ->> 'cantidad')::numeric, 0))));
    end if;
  end loop;

  update public.pedidos_sucursales p set
    items = v_items,
    notas = case
      when coalesce(new.notas, '') = '' or pg_catalog.strpos(coalesce(p.notas, ''), new.notas) > 0 then p.notas
      else pg_catalog.concat_ws(' · ', nullif(p.notas, ''), new.notas) end,
    solicitante = case
      when coalesce(new.solicitante, '') = '' or pg_catalog.strpos(coalesce(p.solicitante, ''), new.solicitante) > 0 then p.solicitante
      else pg_catalog.concat_ws(', ', nullif(p.solicitante, ''), new.solicitante) end
  where p.id = v_prev.id;

  return null; -- no se crea otro pedido: ya quedó dentro del primero
end
$$;

revoke all on function public.pedido_unir_mismo_dia() from public, anon, authenticated;

drop trigger if exists pedido_unir_mismo_dia on public.pedidos_sucursales;
create trigger pedido_unir_mismo_dia
  before insert on public.pedidos_sucursales
  for each row execute function public.pedido_unir_mismo_dia();

notify pgrst, 'reload schema';

select 'instalado: 14-unir-pedidos-mismo-dia' as resultado;
