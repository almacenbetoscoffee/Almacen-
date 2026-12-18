# Pendientes

Ideas acordadas para hacer más adelante. Al retomar una, se borra de aquí cuando quede publicada.

## Mensajes entre el panel y la app de Pedidos (con aviso push)

**Qué se quiere:** que el almacén (panel) y cada sucursal (app de Pedidos) puedan mandarse mensajes, y que al llegar uno suene una notificación push en el teléfono o la computadora, aunque la app esté cerrada.

**Lo que ya existe y se puede reutilizar:**
- Avisos push funcionando en Pedidos: `pedidos/push.js`, el service worker de Pedidos y las suscripciones guardadas en Supabase.
- La Edge Function `recordatorio-pedidos` ya manda push con las llaves VAPID (secretos `VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY` y `VAPID_SUBJECT` en Supabase) y el aviso de "producto disponible" se dispara desde la base de datos con `pg_net`.
- Cuentas por sucursal (`app_accounts`) para saber quién escribe y a quién va cada mensaje.

**Propuesta para empezar:**
1. Tabla `mensajes` en Supabase: sucursal, remitente (`almacen` o la sucursal), texto, creado, leído. Con RLS: cada sucursal solo ve y escribe sus mensajes; el administrador ve todos.
2. Panel: una sección "Mensajes" con una conversación por sucursal, un contador de no leídos y un botón para escribir a una sucursal o a todas.
3. Pedidos: una pestaña o un apartado "Mensajes" con la conversación con el almacén y su contador en la barra de pestañas.
4. Push: al insertar un mensaje, un trigger llama a la Edge Function y esta avisa al otro lado: a los teléfonos de la sucursal o al administrador (hace falta registrar también el push en el panel).
5. Tiempo real con Supabase Realtime para que el mensaje aparezca sin recargar si la app está abierta.

**Por decidir al retomarlo:** si los mensajes pueden ligarse a un pedido (por ejemplo "¿me mandas 2 más de esto?"), si se permiten fotos, y cuánto tiempo se guardan.

## Otros pendientes
- Limpiar los pedidos viejos que siguen "En camino" porque nadie los marcó como recibidos (SUCURSAL 35 tenía 34), sin tocar los del día.
- Revisar en un teléfono real que la pestaña Bodega del rediseño muestre bien qué está pendiente y qué ya está hecho.
