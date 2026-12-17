-- =========================================================================
-- 12 · Empaque de surtido por producto
--
-- Cuántas piezas van juntas cuando el almacén surte a una sucursal
-- (ej. VASOS 16OZ = 50, una manga). El pedido sugerido de "Mi bodega" se
-- redondea SIEMPRE hacia arriba a empaques completos: si faltan 65 y el
-- empaque es de 50, se piden 100. Vacío o 1 = piezas exactas.
--
-- Es el mismo para todas las sucursales. Se define en el panel, en
-- Sucursales → Stock objetivo (columna "Empaque").
--
-- Correr una sola vez en Supabase → SQL Editor. Se puede volver a correr.
-- =========================================================================

alter table public.productos
  add column if not exists empaque_surtido integer
  check (empaque_surtido is null or empaque_surtido between 1 and 100000);

notify pgrst, 'reload schema';
