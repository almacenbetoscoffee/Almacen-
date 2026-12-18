-- =========================================================================
-- 15 · Mensajes entre el almacén (panel) y las sucursales (app de Pedidos)
--
-- · Una conversación por sucursal. El almacén escribe desde el panel
--   (sección "Mensajes"); la sucursal contesta desde la pestaña "Mensajes"
--   de la app de Pedidos.
-- · Cuando el almacén manda un mensaje, la base de datos le pide a la Edge
--   Function de avisos (recordatorio-pedidos) que mande la notificación push
--   a los teléfonos de esa sucursal. Si esa llamada fallara, la revisión de
--   cada hora lo manda.
-- · Los mensajes se borran solos a los 90 días.
--
-- Correr una sola vez en Supabase → SQL Editor. Se puede volver a correr.
-- Usa los mismos secretos del Vault de los avisos (pedidos_push_function_url
-- y pedidos_push_cron_secret): no hay que configurar nada más.
-- =========================================================================

create table if not exists public.mensajes (
  id              bigserial primary key,
  sucursal        text not null,
  de              text not null check (de in ('almacen', 'sucursal')),
  autor           text not null default '',
  texto           text not null check (char_length(btrim(texto)) between 1 and 1000),
  creado_en       timestamptz not null default now(),
  leido_en        timestamptz,       -- cuándo lo leyó el otro lado
  push_enviado_en timestamptz        -- cuándo salió la notificación push
);
-- Identificador que pone la app al enviar: si la señal falla y el teléfono
-- reintenta, el mismo mensaje no se guarda dos veces.
alter table public.mensajes add column if not exists cliente_id text;
create unique index if not exists mensajes_cliente_id_uidx on public.mensajes (cliente_id);
create index if not exists mensajes_sucursal_idx on public.mensajes (sucursal, creado_en desc);
create index if not exists mensajes_push_pendiente_idx
  on public.mensajes (creado_en) where push_enviado_en is null and de = 'almacen';

alter table public.mensajes enable row level security;

drop policy if exists administrator_all on public.mensajes;
create policy administrator_all on public.mensajes
  for all to authenticated
  using ((select public.app_role()) = 'admin')
  with check ((select public.app_role()) = 'admin');

drop policy if exists branch_mensajes_read on public.mensajes;
create policy branch_mensajes_read on public.mensajes
  for select to authenticated
  using (sucursal = (select public.app_branch()));

-- La sucursal solo escribe en su propia conversación y siempre como "sucursal".
drop policy if exists branch_mensajes_insert on public.mensajes;
create policy branch_mensajes_insert on public.mensajes
  for insert to authenticated
  with check (sucursal = (select public.app_branch()) and de = 'sucursal'
              and leido_en is null and push_enviado_en is null);

revoke all on public.mensajes from anon;
grant select, insert on public.mensajes to authenticated;
grant update, delete on public.mensajes to authenticated;  -- solo admin, por la política
grant usage on sequence public.mensajes_id_seq to authenticated;

do $$
begin
  alter publication supabase_realtime add table public.mensajes;
exception when duplicate_object or undefined_object then null;
end $$;

-- ---------- Marcar como leídos ----------
-- La sucursal marca los del almacén; el admin, los de la sucursal indicada.
create or replace function public.mensajes_marcar_leidos(p_sucursal text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rol text := public.app_role();
  v_n   integer;
begin
  if v_rol = 'admin' then
    update public.mensajes set leido_en = now()
     where sucursal = p_sucursal and de = 'sucursal' and leido_en is null;
  elsif public.app_branch() is not null then
    update public.mensajes set leido_en = now()
     where sucursal = public.app_branch() and de = 'almacen' and leido_en is null;
  else
    return 0;
  end if;
  get diagnostics v_n = row_count;
  return v_n;
end
$$;
revoke all on function public.mensajes_marcar_leidos(text) from public, anon;
grant execute on function public.mensajes_marcar_leidos(text) to authenticated;

-- ---------- Avisar por push al llegar un mensaje del almacén ----------
create or replace function public.mensaje_push_al_insertar()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_url     text;
  v_secreto text;
begin
  if new.de <> 'almacen' then return null; end if;
  begin
    select decrypted_secret into v_url from vault.decrypted_secrets where name = 'pedidos_push_function_url';
    select decrypted_secret into v_secreto from vault.decrypted_secrets where name = 'pedidos_push_cron_secret';
    if v_url is not null and v_secreto is not null then
      perform net.http_post(
        url     := v_url,
        headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-secret', v_secreto),
        body    := jsonb_build_object('mensajes', true));
    end if;
  exception when others then null;
  end;
  return null;
end
$$;

drop trigger if exists mensaje_push_al_insertar on public.mensajes;
create trigger mensaje_push_al_insertar
  after insert on public.mensajes
  for each row execute function public.mensaje_push_al_insertar();
revoke all on function public.mensaje_push_al_insertar() from public, anon, authenticated;

-- ---------- Para la Edge Function de avisos (solo service_role) ----------
-- Toma los mensajes del almacén sin aviso y los marca en el mismo paso, para
-- que dos ejecuciones a la vez no manden la misma notificación dos veces.
create or replace function public.push_mensajes_reclamar()
returns table (sucursal text, cantidad integer, ultimo text)
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.mensajes where creado_en < now() - interval '90 days';
  return query
  with r as (
    update public.mensajes m
       set push_enviado_en = now()
     where m.push_enviado_en is null and m.de = 'almacen'
       and m.leido_en is null and m.creado_en > now() - interval '1 day'
    returning m.id, m.sucursal, m.texto, m.creado_en
  )
  select r.sucursal, count(*)::integer,
         (array_agg(r.texto order by r.creado_en desc, r.id desc))[1]
  from r group by r.sucursal;
end
$$;
revoke all on function public.push_mensajes_reclamar() from public, anon, authenticated;
grant execute on function public.push_mensajes_reclamar() to service_role;

notify pgrst, 'reload schema';
