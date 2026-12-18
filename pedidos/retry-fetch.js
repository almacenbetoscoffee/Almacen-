// Reintentos de red para Supabase (lo usa getSbClient en index.html).
// Solo reintenta lecturas (GET, HEAD, OPTIONS): un envío (POST, PATCH,
// DELETE) que falla por la red pudo haber llegado al servidor, y repetirlo
// podría duplicar un pedido. Los envíos los maneja la cola de pendientes.
(function(){
  var fetchBase = window.fetch.bind(window);
  var LECTURAS = { GET: true, HEAD: true, OPTIONS: true };
  var REINTENTABLE = { 502: true, 503: true, 504: true };
  var INTENTOS = 3;

  function esperar(ms){ return new Promise(function(r){ setTimeout(r, ms); }); }
  function abortado(signal){
    return signal && signal.aborted
      ? (signal.reason || new DOMException('La solicitud se canceló.', 'AbortError'))
      : null;
  }

  window.fetchWithRetry = async function(input, init){
    var metodo = String((init && init.method) || (input instanceof Request ? input.method : 'GET')).toUpperCase();
    var signal = (init && init.signal) || (input instanceof Request ? input.signal : null);
    var intentos = LECTURAS[metodo] ? INTENTOS : 1;
    var ultimo = null;
    for (var i = 0; i < intentos; i++) {
      if (i) await esperar(600 * Math.pow(2, i - 1));
      var cancelado = abortado(signal);
      if (cancelado) throw cancelado;
      try {
        var res = await fetchBase(input, init);
        if (REINTENTABLE[res.status] && i < intentos - 1) { ultimo = res; continue; }
        return res;
      } catch (err) {
        if (err && err.name === 'AbortError') throw err;
        ultimo = err;
      }
    }
    if (ultimo instanceof Response) return ultimo;
    throw ultimo || new TypeError('No se pudo conectar.');
  };
})();
