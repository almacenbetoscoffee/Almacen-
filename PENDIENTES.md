# Pendientes

Ideas acordadas para hacer más adelante. Al retomar una, se borra de aquí cuando quede publicada.

## Mensajes entre el panel y la app de Pedidos: HECHO (falta activarlo)

Hecho en el código: sección "Mensajes" en el panel, pestaña "Mensajes" en Pedidos
y aviso push a los teléfonos de la sucursal cuando el almacén escribe.
Para activarlo: correr `supabase/sql/15-mensajes.sql` y volver a publicar la
Edge Function `recordatorio-pedidos`.
Ideas para después: aviso push también al panel, fotos, ligar un mensaje a un pedido.

## Otros pendientes
- Limpiar los pedidos viejos que siguen "En camino" porque nadie los marcó como recibidos (SUCURSAL 35 tenía 34), sin tocar los del día.
- Revisar en un teléfono real que la pestaña Bodega del rediseño muestre bien qué está pendiente y qué ya está hecho.
