// Avisos de la app de Pedidos.
// - Registra el service worker (sw.js).
// - "Activar avisos": pide permiso, registra el teléfono y lo guarda en
//   push_subscriptions (cada cuenta solo puede tocar sus propios registros).
// - "Enviar prueba": pide a la Edge Function un aviso de prueba.
// - "Desactivar" y cerrar sesión: quitan el registro de este teléfono, para
//   que no siga recibiendo avisos de la sucursal (window.pushDisableDevice).
// Depende de index.html: getSbClient(), accountProfile y el evento
// 'push-account-ready' que se lanza al verificar la cuenta.
(function(){
  var CFG = window.PUSH_CONFIG || {};
  function $(id){ return document.getElementById(id); }
  var ui = {
    status: $('push-status'), assign: $('push-assignment'), time: $('push-time'), tz: $('push-tz'),
    enable: $('push-enable'), test: $('push-test'), disable: $('push-disable')
  };
  var hayServiceWorker = 'serviceWorker' in navigator && window.isSecureContext;
  var soportado = hayServiceWorker && 'PushManager' in window && 'Notification' in window;
  var registro = null;
  var llavePublica = null;
  var asignado = null;
  var activo = false;
  var ocupado = false;

  function estado(msg){ if (ui.status) ui.status.textContent = msg; }
  function cliente(){ return typeof getSbClient === 'function' ? getSbClient() : null; }
  function hhmm(v){ return String(v || '').slice(0, 5); }
  function nombreZona(z){ return String(z || '').replace('America/', '').replace(/_/g, ' '); }
  function sesionLista(){
    try { return typeof accountProfile !== 'undefined' && !!accountProfile; } catch (e) { return false; }
  }
  function esIPhone(){
    return /iphone|ipad|ipod/i.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
  }
  function instalada(){
    return (window.matchMedia && matchMedia('(display-mode: standalone)').matches) || navigator.standalone === true;
  }

  // El service worker se registra siempre (también sirve para abrir sin señal).
  var swRegistrado = hayServiceWorker
    ? navigator.serviceWorker.register(CFG.serviceWorker || './sw.js').then(function(r){ registro = r; return r; }).catch(function(){ return null; })
    : Promise.resolve(null);

  async function swListo(){
    var r = await swRegistrado;
    if (!r) return null;
    return Promise.race([
      navigator.serviceWorker.ready,
      new Promise(function(ok){ setTimeout(function(){ ok(null); }, 8000); })
    ]);
  }
  async function suscripcionActual(){
    var reg = await swListo();
    return reg ? reg.pushManager.getSubscription() : null;
  }

  function aBytes(b64){
    var relleno = '='.repeat((4 - b64.length % 4) % 4);
    var raw = atob((b64 + relleno).replace(/-/g, '+').replace(/_/g, '/'));
    var out = new Uint8Array(raw.length);
    for (var i = 0; i < raw.length; i++) out[i] = raw.charCodeAt(i);
    return out;
  }
  function mismaLlave(sub, llave){
    var k = sub && sub.options && sub.options.applicationServerKey;
    if (!k) return true; // el navegador no la informa: no forzar un registro nuevo
    var a = new Uint8Array(k), b = aBytes(llave);
    if (a.length !== b.length) return false;
    for (var i = 0; i < a.length; i++) if (a[i] !== b[i]) return false;
    return true;
  }
  async function obtenerLlave(){
    if (llavePublica) return llavePublica;
    var r = await fetch(CFG.functionUrl, { method: 'GET', cache: 'no-store' });
    var d = await r.json().catch(function(){ return {}; });
    if (!r.ok || !/^[A-Za-z0-9_-]{87}$/.test(d.vapid_public_key || '')) {
      throw Error('El servidor de avisos todavía no está listo. Avisa al administrador.');
    }
    llavePublica = d.vapid_public_key;
    return llavePublica;
  }

  function opcion(sel, valor, texto){
    if (!sel || !valor) return;
    var existe = false;
    for (var i = 0; i < sel.options.length; i++) if (sel.options[i].value === valor) existe = true;
    if (!existe) sel.add(new Option(texto || valor, valor));
    sel.value = valor;
  }
  function llenarSelects(){
    if (ui.time && !ui.time.options.length) {
      for (var m = 6 * 60; m <= 22 * 60; m += 30) {
        var v = String(Math.floor(m / 60)).padStart(2, '0') + ':' + String(m % 60).padStart(2, '0');
        ui.time.add(new Option(v, v));
      }
      ui.time.value = CFG.horaPredeterminada || '09:00';
    }
    if (ui.tz && !ui.tz.options.length) {
      var zonas = (CFG.zonas || []).slice();
      var local = '';
      try { local = Intl.DateTimeFormat().resolvedOptions().timeZone || ''; } catch (e) {}
      if (local && zonas.indexOf(local) < 0) zonas.unshift(local);
      zonas.forEach(function(z){ ui.tz.add(new Option(nombreZona(z), z)); });
      if (zonas.length) ui.tz.value = zonas.indexOf(local) >= 0 ? local : zonas[0];
    }
  }
  function botones(listo){
    var bloqueado = !listo || ocupado;
    if (ui.enable) {
      ui.enable.disabled = bloqueado;
      ui.enable.textContent = activo && !asignado ? 'Guardar horario' : 'Activar avisos';
      if (activo && asignado) ui.enable.disabled = true;
    }
    if (ui.test) ui.test.disabled = bloqueado || !activo;
    if (ui.disable) ui.disable.disabled = bloqueado || !activo;
    var horarioFijo = bloqueado || !!asignado;
    if (ui.time) ui.time.disabled = horarioFijo;
    if (ui.tz) ui.tz.disabled = horarioFijo;
  }

  // Horario que el almacén asigna a la sucursal (push_branch_schedules).
  // Si existe, manda sobre la hora elegida en el teléfono.
  async function cargarAsignacion(){
    asignado = null;
    try {
      var r = await cliente().from('push_branch_schedules').select('tz,hora').limit(1).maybeSingle();
      if (!r.error && r.data && r.data.hora) asignado = { tz: r.data.tz, hora: hhmm(r.data.hora) };
    } catch (e) {}
    if (ui.assign) {
      ui.assign.textContent = asignado
        ? 'Horario asignado por el almacén: ' + asignado.hora + (asignado.tz ? ' (' + nombreZona(asignado.tz) + ')' : '') + '.'
        : 'Sin horario asignado por el almacén: elige la hora y la zona.';
    }
    if (asignado) { opcion(ui.time, asignado.hora); if (asignado.tz) opcion(ui.tz, asignado.tz, nombreZona(asignado.tz)); }
  }

  async function guardarRegistro(sub){
    var c = cliente();
    var s = await c.auth.getSession();
    var sesion = s && s.data && s.data.session;
    if (!sesion) throw Error('Inicia sesión primero.');
    var j = sub.toJSON();
    var fila = {
      endpoint: j.endpoint, user_id: sesion.user.id,
      p256dh: j.keys && j.keys.p256dh, auth: j.keys && j.keys.auth,
      tz: ui.tz ? ui.tz.value : null, hora: ui.time ? ui.time.value : null
    };
    var r = await c.from('push_subscriptions').upsert(fila, { onConflict: 'endpoint' });
    if (r.error) throw Error('No se pudo guardar este teléfono. Si antes se usó con otra cuenta, cierra sesión en esa cuenta primero; si no, revisa la conexión.');
  }
  async function borrarRegistro(endpoint){
    var c = cliente();
    if (!c) return;
    var r = await c.from('push_subscriptions').delete().eq('endpoint', endpoint);
    if (r.error) throw Error('No se pudo quitar este teléfono de los avisos. Revisa la conexión.');
  }

  async function refrescar(){
    llenarSelects();
    if (!soportado) {
      activo = false; botones(false);
      estado(esIPhone() && !instalada()
        ? 'En iPhone: abre esta página en Safari, toca Compartir → "Agregar a pantalla de inicio" y activa los avisos desde ese ícono.'
        : 'Este navegador no permite avisos. Usa Chrome en Android o la app agregada a la pantalla de inicio en iPhone.');
      return;
    }
    if (!sesionLista()) { activo = false; botones(false); estado('Inicia sesión para configurar los avisos.'); return; }
    await cargarAsignacion();
    activo = false;
    try {
      var sub = await suscripcionActual();
      if (sub) {
        var r = await cliente().from('push_subscriptions').select('tz,hora').eq('endpoint', sub.endpoint).maybeSingle();
        if (!r.error && r.data) {
          activo = true;
          if (!asignado) {
            if (r.data.tz) opcion(ui.tz, r.data.tz, nombreZona(r.data.tz));
            if (r.data.hora) opcion(ui.time, hhmm(r.data.hora));
          }
        }
      }
    } catch (e) {}
    botones(true);
    if (Notification.permission === 'denied') estado('Los avisos están bloqueados para esta app. Permítelos en los ajustes del navegador y recarga.');
    else estado(activo ? 'Avisos activos en este teléfono.' : 'Avisos desactivados en este teléfono.');
  }

  async function activar(){
    if (ocupado) return;
    ocupado = true; botones(true); estado('Activando avisos…');
    var mensaje = null;
    try {
      var permiso = Notification.permission === 'granted' ? 'granted' : await Notification.requestPermission();
      if (permiso !== 'granted') throw Error('No se dio permiso de notificaciones. Permítelas en los ajustes del navegador.');
      var llave = await obtenerLlave();
      var reg = await swListo();
      if (!reg) throw Error('No se pudo preparar el servicio de avisos. Recarga la app e inténtalo de nuevo.');
      var sub = await reg.pushManager.getSubscription();
      if (sub && !mismaLlave(sub, llave)) {
        await borrarRegistro(sub.endpoint).catch(function(){});
        await sub.unsubscribe().catch(function(){});
        sub = null;
      }
      if (!sub) {
        try { sub = await reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: aBytes(llave) }); }
        catch (e) {
          throw Error('El teléfono no permitió registrar los avisos. Revisa que las notificaciones estén permitidas para esta app y que tengas conexión.');
        }
      }
      await guardarRegistro(sub);
      mensaje = 'Avisos activos en este teléfono. Toca "Enviar prueba" para comprobarlo.';
    } catch (e) {
      mensaje = (e && e.message) || 'No se pudieron activar los avisos.';
    }
    ocupado = false;
    await refrescar();
    estado(mensaje);
  }

  async function probar(){
    if (ocupado) return;
    ocupado = true; botones(true); estado('Enviando prueba…');
    try {
      var s = await cliente().auth.getSession();
      var sesion = s && s.data && s.data.session;
      if (!sesion) throw Error('Inicia sesión primero.');
      var r = await fetch(CFG.functionUrl, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'Authorization': 'Bearer ' + sesion.access_token },
        body: JSON.stringify({ test: true })
      });
      var d = await r.json().catch(function(){ return {}; });
      if (!r.ok) throw Error(d.error || 'No se pudo enviar la prueba.');
      if (d.enviados > 0) estado('Prueba enviada. Debe llegar a este teléfono en unos segundos.');
      else if (d.omitidos > 0) estado('Hoy ya se mandó una prueba a este teléfono. Se puede volver a probar mañana.');
      else estado('No se envió la prueba. Toca "Activar avisos" e inténtalo otra vez.');
    } catch (e) {
      estado((e && e.message) || 'No se pudo enviar la prueba.');
    } finally {
      ocupado = false; botones(true);
    }
  }

  // Cierre de sesión (index.html la llama antes de salir): quita este
  // teléfono de los avisos para que no siga recibiendo los de la sucursal.
  window.pushDisableDevice = async function(){
    if (!soportado) return;
    var sub = await suscripcionActual();
    if (!sub) return;
    await borrarRegistro(sub.endpoint);
    await sub.unsubscribe().catch(function(){});
  };

  async function desactivar(){
    if (ocupado) return;
    ocupado = true; botones(true); estado('Desactivando…');
    var mensaje = 'Avisos desactivados en este teléfono.';
    try { await window.pushDisableDevice(); }
    catch (e) { mensaje = (e && e.message) || 'No se pudieron desactivar los avisos.'; }
    ocupado = false;
    await refrescar();
    estado(mensaje);
  }

  if (ui.enable) ui.enable.addEventListener('click', activar);
  if (ui.test) ui.test.addEventListener('click', probar);
  if (ui.disable) ui.disable.addEventListener('click', desactivar);
  window.addEventListener('push-account-ready', function(){ refrescar(); });
  refrescar();
})();
