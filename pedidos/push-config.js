// Configuración de los avisos de la app de Pedidos.
// La llave pública de avisos (VAPID) NO va aquí: push.js la pide a la Edge
// Function al activar los avisos, así siempre coincide con la de Supabase.
window.PUSH_CONFIG = Object.freeze({
  functionUrl: 'https://dazrpiahziobnhzbjgmp.supabase.co/functions/v1/recordatorio-pedidos',
  serviceWorker: './sw.js',
  horaPredeterminada: '09:00',
  zonas: [
    'America/Hermosillo',
    'America/Mazatlan',
    'America/Chihuahua',
    'America/Tijuana',
    'America/Mexico_City',
    'America/Monterrey',
    'America/Cancun'
  ]
});
