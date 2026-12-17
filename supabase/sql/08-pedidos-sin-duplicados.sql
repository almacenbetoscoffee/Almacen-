-- =========================================================================
-- 08 · Un pedido de sucursal no se puede guardar dos veces
--
-- La app de Pedidos pone una referencia única (pedidoRef) en cada pedido.
-- Si por conexión lenta o un reintento llega dos veces, Supabase rechaza el
-- segundo y la app lo toma como "ya estaba enviado".
-- Los pedidos viejos no tienen referencia y no se ven afectados.
--
-- Correr una sola vez en Supabase → SQL Editor. Se puede volver a correr.
-- =========================================================================

create unique index if not exists pedidos_sucursales_pedido_ref_unico
  on public.pedidos_sucursales (((items::jsonb -> 0 ->> 'pedidoRef')))
  where (items::jsonb -> 0 ->> 'pedidoRef') is not null;
