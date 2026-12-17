-- =========================================================================
-- 10 · "Ya hay disponible": avisar a la sucursal cuando llega lo que le faltó
--
-- Cuando entra al almacén un producto que estaba agotado (stock pasa de 0 a
-- 1 o más), se crea un aviso para cada sucursal a la que le FALTÓ ese
-- producto en un pedido preparado en los últimos 7 días y que no lo ha
-- vuelto a pedir desde entonces.
--
-- · La app de Pedidos muestra el aviso en vivo, con botón "Agregar".
-- · La Edge Function de avisos manda la notificación push al teléfono EN EL
--   MOMENTO de la entrada (la base de datos la llama sola con pg_net). Si esa
--   llamada fallara, la revisión de cada hora del aviso diario lo manda.
--
-- Correr una sola vez en Supabase → SQL Editor. Se puede volver a correr.
-- Usa los mismos secretos del Vault que la tarea 'pedidos-push-cada-hora'
-- (pedidos_push_function_url y pedidos_push_cron_secret): no hay que configurar nada más.
-- =========================================================================

create table if not exists public.avisos_disponibilidad (
  id          bigserial primary key,
  sucursal    text not null,
  producto_id bigint not null references public.productos(id) on delete cascade,
  creado_en   timestamptz not null default now(),
  enviado_en  timestamptz            -- cuándo salió la notificación push
);
create index if not exists avisos_disponibilidad_sucursal_idx
  on public.avisos_disponibilidad (sucursal, creado_en desc);
create index if not exists avisos_disponibilidad_pendientes_idx
  on public.avisos_disponibilidad (creado_en) where enviado_en is null;

alter table public.avisos_disponibilidad enable row level security;

drop policy if exists administrator_all on public.avisos_disponibilidad;
create policy administrator_all on public.avisos_disponibilidad
  for all to authenticated
  using ((select public.app_role()) = 'admin')
  with check ((select public.app_role()) = 'admin');

drop policy if exists branch_avisos_read on public.avisos_disponibilidad;
create policy branch_avisos_read on public.avisos_disponibilidad
  for select to authenticated
  using (sucursal = (select public.app_branch()));

revoke all on public.avisos_disponibilidad from anon;
grant select on public.avisos_disponibilidad to authenticated;

do $$
begin
  alter publication supabase_realtime add table public.avisos_disponibilidad;
exception when duplicate_object or undefined_object then null;
end $$;

-- ---------- Crear avisos al registrar una entrada ----------
create or replace function public.aviso_disponibilidad_tras_entrada()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_despues numeric;
  v_nuevos  integer;
  v_url     text;
  v_secreto text;
begin
  -- Solo entradas reales al almacén. Las que llevan sucursal son reposiciones
  -- de un pedido que se regresó a pendiente: no son mercancía nueva.
  if new.tipo <> 'entrada' or coalesce(new.sucursal, '') <> '' then
    return null;
  end if;

  select coalesce(sum(case when m.tipo = 'entrada' then m.cantidad::numeric
                           when m.tipo = 'salida'  then -m.cantidad::numeric
                           else 0 end), 0)
    into v_despues
  from public.movimientos m
  where m.producto_id = new.producto_id;

  -- ¿Estaba agotado justo antes de esta entrada y ahora ya hay?
  if v_despues < 1 or (v_despues - new.cantidad::numeric) >= 1 then
    return null;
  end if;

  -- Un aviso nunca debe impedir que se registre la entrada: si algo falla
  -- aquí, se omite el aviso y la entrada se guarda igual (ver exception).
  insert into public.avisos_disponibilidad (sucursal, producto_id)
  select distinct p.sucursal, new.producto_id
  from public.pedidos_sucursales p
  cross join lateral jsonb_array_elements(
    case when jsonb_typeof(p.items::jsonb) = 'array' then p.items::jsonb else '[]'::jsonb end) as x(it)
  where p.estado = 'Preparado'
    and p.creado_en > now() - interval '7 days'
    and coalesce(p.sucursal, '') <> ''
    and (it->>'productoId') = new.producto_id::text
    and (it->>'faltante') ~ '^[0-9]+$' and (it->>'faltante')::integer > 0
    -- Ya lo volvió a pedir después: no hace falta avisar.
    and not exists (
      select 1 from public.pedidos_sucursales p2
      cross join lateral jsonb_array_elements(
        case when jsonb_typeof(p2.items::jsonb) = 'array' then p2.items::jsonb else '[]'::jsonb end) as y(it2)
      where p2.sucursal = p.sucursal and p2.creado_en > p.creado_en
        and (it2->>'productoId') = new.producto_id::text)
    -- No repetir el mismo aviso el mismo día.
    and not exists (
      select 1 from public.avisos_disponibilidad a
      where a.sucursal = p.sucursal and a.producto_id = new.producto_id
        and a.creado_en > now() - interval '1 day');

  get diagnostics v_nuevos = row_count;
  if v_nuevos > 0 then
    -- Avisar YA: pedirle a la Edge Function que mande el push. pg_net lo
    -- envía en segundo plano al terminar de guardar, sin hacer esperar a
    -- quien registró la entrada. Si falta configurar algo, no pasa nada: la
    -- revisión de cada hora lo manda.
    begin
      select decrypted_secret into v_url from vault.decrypted_secrets where name = 'pedidos_push_function_url';
      select decrypted_secret into v_secreto from vault.decrypted_secrets where name = 'pedidos_push_cron_secret';
      if v_url is not null and v_secreto is not null then
        perform net.http_post(
          url     := v_url,
          headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-secret', v_secreto),
          body    := jsonb_build_object('disponibles', true));
      end if;
    exception when others then null;
    end;
  end if;

  return null;
exception when others then
  return null;
end
$$;

drop trigger if exists aviso_disponibilidad_tras_entrada on public.movimientos;
create trigger aviso_disponibilidad_tras_entrada
  after insert on public.movimientos
  for each row execute function public.aviso_disponibilidad_tras_entrada();

-- ---------- Para la Edge Function de avisos (solo service_role) ----------
-- Toma los avisos sin enviar y los marca como enviados en el mismo paso, para
-- que dos ejecuciones a la vez no manden la misma notificación dos veces.
create or replace function public.push_disponibles_reclamar()
returns table (sucursal text, productos text[])
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.avisos_disponibilidad where creado_en < now() - interval '30 days';
  return query
  with r as (
    update public.avisos_disponibilidad a
       set enviado_en = now()
     where a.enviado_en is null and a.creado_en > now() - interval '2 days'
    returning a.sucursal, a.producto_id
  )
  select r.sucursal, array_agg(distinct pr.nombre order by pr.nombre)
  from r join public.productos pr on pr.id = r.producto_id
  group by r.sucursal;
end
$$;

create or replace function public.push_dispositivos_sucursal(p_sucursal text)
returns table (endpoint text, p256dh text, auth text)
language sql
stable
security definer
set search_path = ''
as $$
  select s.endpoint, s.p256dh, s.auth
  from public.push_subscriptions s
  join public.app_accounts a on a.user_id = s.user_id
   and a.active and a.role = 'branch' and a.branch = p_sucursal
$$;

revoke all on function public.push_disponibles_reclamar() from public, anon, authenticated;
revoke all on function public.push_dispositivos_sucursal(text) from public, anon, authenticated;
grant execute on function public.push_disponibles_reclamar() to service_role;
grant execute on function public.push_dispositivos_sucursal(text) to service_role;
revoke all on function public.aviso_disponibilidad_tras_entrada() from public, anon, authenticated;

notify pgrst, 'reload schema';
