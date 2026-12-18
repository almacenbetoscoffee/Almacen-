// Service worker de la app de Pedidos.
// 1. Muestra los avisos que manda la Edge Function recordatorio-pedidos.
// 2. Al tocar un aviso, abre la app (o la trae al frente si ya está abierta).
// 3. Guarda la app misma para que abra aunque no haya señal. Los datos
//    (productos, pedidos) siguen dependiendo de la conexión.
const CACHE = 'pedidos-app-v1';
const APP = './';

self.addEventListener('install', event => {
  event.waitUntil(caches.open(CACHE).then(c => c.add(APP)).catch(() => {}));
  self.skipWaiting();
});

self.addEventListener('activate', event => {
  event.waitUntil((async () => {
    const nombres = await caches.keys();
    await Promise.all(nombres.filter(n => n.startsWith('pedidos-app-') && n !== CACHE).map(n => caches.delete(n)));
    await self.clients.claim();
  })());
});

// Solo la página de la app: primero la red (siempre la versión nueva) y,
// sin señal, la copia guardada. Supabase y otros sitios no pasan por aquí.
self.addEventListener('fetch', event => {
  const req = event.request;
  if (req.method !== 'GET' || req.mode !== 'navigate') return;
  if (new URL(req.url).origin !== self.location.origin) return;
  event.respondWith((async () => {
    try {
      const res = await fetch(req);
      if (res.ok) {
        const copia = res.clone();
        caches.open(CACHE).then(c => c.put(APP, copia)).catch(() => {});
      }
      return res;
    } catch (err) {
      const guardada = await caches.match(APP);
      return guardada || Response.error();
    }
  })());
});

self.addEventListener('push', event => {
  let datos = {};
  try { datos = event.data ? event.data.json() : {}; }
  catch (e) { datos = { body: event.data ? event.data.text() : '' }; }
  const opciones = {
    body: datos.body || '',
    icon: './icon-192.png',
    badge: './icon-192.png',
    data: { url: datos.url || APP }
  };
  if (datos.tag) { opciones.tag = datos.tag; opciones.renotify = true; }
  event.waitUntil(self.registration.showNotification(datos.title || 'Pedido a Almacén', opciones));
});

self.addEventListener('notificationclick', event => {
  event.notification.close();
  let destino;
  try { destino = new URL((event.notification.data && event.notification.data.url) || APP, self.location.href); }
  catch (e) { destino = new URL(APP, self.location.href); }
  // Solo se abre la propia app, nunca otro sitio.
  if (destino.origin !== self.location.origin) destino = new URL(APP, self.location.href);
  event.waitUntil((async () => {
    const ventanas = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    for (const v of ventanas) {
      if (new URL(v.url).origin === self.location.origin && 'focus' in v) {
        // La app ya está abierta: decirle a qué pestaña ir (por ejemplo, Mensajes).
        try { v.postMessage({ tipo: 'abrir', url: destino.href }); } catch (e) {}
        return v.focus();
      }
    }
    return self.clients.openWindow(destino.href);
  })());
});
