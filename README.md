# Almacén

Sistema de inventario de BETO'S COFFEE: almacén central y cuatro sucursales
(COBACH, CENTRO, CBTIS y SUCURSAL 35), sobre Supabase.

## Qué hay aquí

| Carpeta | Qué es | Quién lo usa |
|---|---|---|
| `panel/` | Panel del almacén: stock, pedidos de sucursales, stock objetivo, reportes, tickets térmicos | Administrador (computadora o iPhone) |
| `pedidos/` | App de Pedidos: hacer pedido, "Mi bodega" (salida de turno, recibir pedidos, conteo), pedido sugerido, avisos | Sucursales (teléfono) |
| `escaner/` | Escáner del almacén: entradas y salidas con QR propios y códigos de barras de proveedor | Almacén (teléfono) |
| `supabase/sql/` | Cambios a la base de datos (07 al 14) | Se corren en Supabase → SQL Editor |
| `supabase/edge-function/` | Función `recordatorio-pedidos`: aviso diario y "Ya hay disponible" por notificación push | Supabase → Edge Functions |

Cada app es una sola página HTML.

## Publicación (Cloudflare Workers)

Cada app es un Worker de Cloudflare conectado a este repositorio. Al guardar
un cambio en `main`, Cloudflare publica la app sola en uno o dos minutos, en
la misma dirección de siempre. No hay que subir archivos a mano.

| Carpeta | Worker | Archivo de configuración |
|---|---|---|
| `panel/` | `inventario` | `panel/wrangler.jsonc` |
| `escaner/` | `scaner-almacen` | `escaner/wrangler.jsonc` |
| `pedidos/` | `pedido-sucursales` | `pedidos/wrangler.jsonc` |

En Cloudflare, en cada Worker: **Settings → Build → Connect** al repositorio,
rama `main`, **Root directory** con la carpeta de la app (`panel`,
`escaner` o `pedidos`), **Build command** vacío y **Deploy command** `npx wrangler deploy`.
En **Build watch paths** poner solo su carpeta (por ejemplo `panel/*`) para
que un cambio en una app no vuelva a publicar las otras.

El nombre (`name`) de cada `wrangler.jsonc` tiene que ser igual al del
Worker; si no coincide, Cloudflare rechaza la publicación y la app queda
como estaba. `.assetsignore` evita que el archivo de configuración se
publique.

El escáner antes se llamaba `escaner-inventario-sucursales.html`; el archivo
`escaner/_redirects` manda esa dirección vieja a la nueva.

## Orden de instalación de la base de datos

Correr en Supabase → SQL Editor, en este orden. Todos se pueden volver a
correr sin romper nada.

1. `07-preparar-pedido.sql`: preparar o revertir un pedido en una sola transacción.
2. `08-pedidos-sin-duplicados.sql`: un pedido no se guarda dos veces.
3. `09-escaner-codigos-de-barras.sql`: códigos de barras y registro seguro del escáner (necesita el 07).
4. `10-avisos-disponible.sql`: aviso de "Ya hay disponible" (usa los secretos del Vault `pedidos_push_function_url` y `pedidos_push_cron_secret`).
5. `11-bodega-sucursal-turnos.sql`: stock objetivo y salida de turno de cada sucursal.
6. `12-empaque-surtido.sql`: empaque de surtido para redondear el pedido sugerido.
7. `13-candado-movimientos-panel.sql`: candado contra movimientos duplicados del panel (necesita el 09). Con él, cada captura del panel se registra una sola vez aunque la señal falle; si no hay señal queda "⏳ pendiente" y se reenvía sola.
8. `14-unir-pedidos-mismo-dia.sql`: si una sucursal manda otro pedido el mismo día y el primero sigue sin preparar, se juntan en uno solo (producto repetido = se queda la cantidad mayor).

Los SQL anteriores al 07 (tablas base, cuentas, push) se instalaron antes de
este repositorio y no están aquí.

## Avisos de la app de Pedidos

- `pedidos/push.js`: botones de avisos (activar, prueba, desactivar), horario
  asignado por el almacén y baja del teléfono al cerrar sesión.
- `pedidos/sw.js`: muestra los avisos, abre la app al tocarlos y la deja
  guardada para abrir sin señal.
- `pedidos/push-config.js`: dirección de la Edge Function, horas y zonas.
- `pedidos/retry-fetch.js`: reintenta solo lecturas; nunca un envío, para no
  duplicar pedidos.
- La llave pública de avisos (VAPID) no se copia en ningún archivo: la app la
  pide a la Edge Function `recordatorio-pedidos` (campo `vapid_public_key`).

## Seguridad

Las apps solo llevan la clave **pública** (`anon`) de Supabase; lo protege la
seguridad por filas (RLS) de la base de datos. Nunca subir aquí la clave
`service_role`, el `CRON_SECRET` ni las llaves VAPID privadas: viven en los
secretos de Supabase.
