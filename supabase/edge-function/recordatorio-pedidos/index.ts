import { createClient } from 'npm:@supabase/supabase-js@2.45.4';
import webpush from 'npm:web-push@3.6.7';
import { createECDH, timingSafeEqual } from 'node:crypto';
import { Buffer } from 'node:buffer';

// Los errores de configuración se capturan: no impiden iniciar el servidor.
function clean(name: string): string {
 let v=(Deno.env.get(name)||'').trim();
 for(let n=0;n<3;n++){
  v=v.replace(/^["'`]+|["'`]+$/g,'').trim();
  v=v.replace(new RegExp('^(?:export\\s+)?'+name+'\\s*(?:=|:)\\s*','i'),'').trim();
 }
 return v.replace(/\s+/g,'');
}
function key(name:string){return clean(name).replace(/=+$/,'');}
const problems:string[]=[];
const url=clean('SUPABASE_URL');
const role=clean('SUPABASE_SERVICE_ROLE_KEY');
const publicKey=key('VAPID_PUBLIC_KEY');
const privateKey=key('VAPID_PRIVATE_KEY');
let subject=clean('VAPID_SUBJECT');
const cronSecret=key('CRON_SECRET');
const appUrl=clean('APP_URL');
let origin='';
let db:ReturnType<typeof createClient>|null=null;
try{
 const app=new URL(appUrl);
 if(app.protocol!=='https:' || app.username || app.password)throw Error();
 origin=app.origin;
}catch{problems.push('APP_URL debe ser la URL HTTPS completa de tu app.');}
if(!/^https:\/\/[^/]+$/.test(url))problems.push('SUPABASE_URL falta o no es válida.');
if(!role)problems.push('Falta SUPABASE_SERVICE_ROLE_KEY (secreto automático del proyecto).');
if(!/^[A-Za-z0-9_-]{32,}$/.test(cronSecret))problems.push('CRON_SECRET debe tener al menos 32 caracteres aleatorios, sin espacios.');
if(!subject.startsWith('mailto:'))subject='mailto:'+subject;
if(!/^mailto:[^@\s:]+@[^@\s]+\.[^@\s]+$/.test(subject))problems.push('VAPID_SUBJECT debe contener un correo real de contacto.');
try{
 if(!/^[A-Za-z0-9_-]{87}$/.test(publicKey) || !/^[A-Za-z0-9_-]{43}$/.test(privateKey))throw Error();
 const ec=createECDH('prime256v1');ec.setPrivateKey(Buffer.from(privateKey,'base64url'));
 if(ec.getPublicKey().toString('base64url')!==publicKey)throw Error();
 webpush.setVapidDetails(subject,publicKey,privateKey);
}catch{problems.push('Llaves VAPID inválidas o de parejas distintas. Genera ambas juntas y copia solo sus valores.');}
try{if(url && role)db=createClient(url,role,{auth:{persistSession:false,autoRefreshToken:false}});}catch{problems.push('No se pudo crear el cliente de Supabase. Revisa sus secretos.');}
function cors(){return {'Access-Control-Allow-Origin':origin || 'null','Access-Control-Allow-Headers':'authorization, apikey, content-type, x-client-info, x-cron-secret','Access-Control-Allow-Methods':'GET, POST, OPTIONS','Vary':'Origin','Cache-Control':'no-store'};}
function json(data:unknown,status=200){return new Response(JSON.stringify(data,null,2),{status,headers:{...cors(),'Content-Type':'application/json; charset=utf-8'}});}
function cronAuthorized(value:string|null){
 if(!value || !cronSecret)return false;
 const a=Buffer.from(value),b=Buffer.from(cronSecret);
 return a.length===b.length && timingSafeEqual(a,b);
}
function endpointAllowed(value:string){
 try{
  const u=new URL(value);
  const h=u.hostname;
  return u.protocol==='https:' && !u.username && !u.password && (!u.port || u.port==='443') && (
   h==='fcm.googleapis.com' || h==='updates.push.services.mozilla.com' ||
   h.endsWith('.push.services.mozilla.com') || h==='web.push.apple.com' ||
   h.endsWith('.push.apple.com') || h.endsWith('.notify.windows.com')
  );
 }catch{return false;}
}
function localDay(tz:string){
 const p=new Intl.DateTimeFormat('en-CA',{timeZone:tz,year:'numeric',month:'2-digit',day:'2-digit'}).formatToParts(new Date());
 const get=(type:string)=>p.find(x=>x.type===type)?.value;
 return `${get('year')}-${get('month')}-${get('day')}`;
}
// "Ya hay disponible" (10-avisos-disponible.sql): productos que le faltaron a
// una sucursal y acaban de entrar al almacén. push_disponibles_reclamar marca
// los avisos como enviados al tomarlos, así dos ejecuciones a la vez no
// mandan lo mismo dos veces. Nunca lanza error: no debe frenar el aviso diario.
async function enviarDisponibles(){
 let enviados=0,fallidos=0,eliminados=0;
 try{
  const r=await db!.rpc('push_disponibles_reclamar');
  if(r.error)return {disponibles_error:'Falta correr 10-avisos-disponible.sql o revisar sus permisos.'};
  for(const aviso of (r.data||[]) as {sucursal:string,productos:string[]}[]){
   const nombres=aviso.productos||[];
   if(!nombres.length)continue;
   const lista=nombres.length<=3?nombres.join(', '):nombres.slice(0,3).join(', ')+' y '+(nombres.length-3)+' más';
   const subs=await db!.rpc('push_dispositivos_sucursal',{p_sucursal:aviso.sucursal});
   if(subs.error){fallidos++;continue;}
   await Promise.all(((subs.data||[]) as any[]).map(async(row)=>{
    try{
     if(!endpointAllowed(row.endpoint)){fallidos++;return;}
     await webpush.sendNotification({endpoint:row.endpoint,keys:{p256dh:row.p256dh,auth:row.auth}},JSON.stringify({
      title:'Ya hay disponible en el almacén',
      body:'Ya puedes pedir: '+lista,
      tag:'disponible-'+Date.now(),
      url:appUrl
     }),{TTL:86400,urgency:'normal',timeout:8000});
     enviados++;
    }catch(error){
     const code=Number((error as {statusCode?:number}).statusCode);
     if(code===404 || code===410){
      const removed=await db!.from('push_subscriptions').delete().eq('endpoint',row.endpoint);
      if(removed.error)fallidos++;else eliminados++;
     }else{
      fallidos++;
      console.warn('Fallo de envío push (disponible). Estado del proveedor:',Number.isFinite(code)?code:'sin código');
     }
    }
   }));
  }
 }catch{
  return {disponibles_enviados:enviados,disponibles_fallidos:fallidos+1,disponibles_eliminados:eliminados};
 }
 return {disponibles_enviados:enviados,disponibles_fallidos:fallidos,disponibles_eliminados:eliminados};
}
async function enviarMensajes(){
 let enviados=0,fallidos=0,eliminados=0;
 try{
  const r=await db!.rpc('push_mensajes_reclamar');
  if(r.error)return {mensajes_error:'Falta correr 15-mensajes.sql o revisar sus permisos.'};
  for(const m of (r.data||[]) as {sucursal:string,cantidad:number,ultimo:string}[]){
   const texto=String(m.ultimo||'').replace(/\s+/g,' ').trim();
   const cuerpo=(texto.length>140?texto.slice(0,137)+'…':texto)+(m.cantidad>1?' (+'+(m.cantidad-1)+' más)':'');
   const subs=await db!.rpc('push_dispositivos_sucursal',{p_sucursal:m.sucursal});
   if(subs.error){fallidos++;continue;}
   await Promise.all(((subs.data||[]) as any[]).map(async(row)=>{
    try{
     if(!endpointAllowed(row.endpoint)){fallidos++;return;}
     await webpush.sendNotification({endpoint:row.endpoint,keys:{p256dh:row.p256dh,auth:row.auth}},JSON.stringify({
      title:'Mensaje del almacén',
      body:cuerpo,
      tag:'mensaje-'+m.sucursal,
      url:appUrl+(appUrl.includes('?')?'&':'?')+'tab=mensajes'
     }),{TTL:86400,urgency:'high',timeout:8000});
     enviados++;
    }catch(error){
     const code=Number((error as {statusCode?:number}).statusCode);
     if(code===404 || code===410){
      const removed=await db!.from('push_subscriptions').delete().eq('endpoint',row.endpoint);
      if(removed.error)fallidos++;else eliminados++;
     }else{
      fallidos++;
      console.warn('Fallo de envío push (mensaje). Estado del proveedor:',Number.isFinite(code)?code:'sin código');
     }
    }
   }));
  }
 }catch{
  return {mensajes_enviados:enviados,mensajes_fallidos:fallidos+1,mensajes_eliminados:eliminados};
 }
 return {mensajes_enviados:enviados,mensajes_fallidos:fallidos,mensajes_eliminados:eliminados};
}

async function diagnostics(){
 const issues=[...problems];let count:number|null=null;
 if(db){
  const r=await db.from('push_subscriptions').select('endpoint',{count:'exact',head:true});
  if(r.error)issues.push('No se pudo leer push_subscriptions: revisa SQL, secretos y conexión.');else count=r.count;
  const check=await db.rpc('push_candidates').limit(1);
  if(check.error)issues.push('No se pudo ejecutar push_candidates: ejecuta 01-tablas.sql y revisa creado_en.');
 }
 // La llave pública VAPID es pública por diseño: la app de Pedidos la pide
 // aquí para registrar el teléfono, así nunca hay que copiarla a mano.
 const vapid=/^[A-Za-z0-9_-]{87}$/.test(publicKey)?{vapid_public_key:publicKey}:{};
 return json({todo_bien:issues.length===0,problemas:issues,dispositivos_registrados:count,...vapid});
}
Deno.serve(async(req:Request)=>{
 if(req.method==='OPTIONS')return new Response(null,{status:204,headers:cors()});
 try{
  // Diagnóstico público deliberado: solo estado, nombres de configuración y conteo.
  if(req.method==='GET')return await diagnostics();
  if(req.method!=='POST')return json({error:'Método no permitido.'},405);
  if(problems.length || !db)return json({todo_bien:false,problemas:problems},503);
  const requestOrigin=req.headers.get('origin');
  if(requestOrigin && requestOrigin!==origin)return json({error:'Origen no autorizado. Revisa APP_URL.'},403);
  let body;
  try{body=await req.json();}catch{return json({error:'Envía un cuerpo JSON válido.'},400);}
  const test=body?.test===true;
  let uid:string|null=null;
  if(test){
   const token=(req.headers.get('authorization')||'').replace(/^Bearer\s+/i,'');
   if(!token)return json({error:'Falta el token de usuario. Inicia sesión.'},401);
   const auth=await db.auth.getUser(token);
   if(auth.error || !auth.data.user)return json({error:'Sesión inválida o vencida. Vuelve a entrar.'},401);
   uid=auth.data.user.id;
   const profile=await db.from('app_accounts').select('role,active').eq('user_id',uid).maybeSingle();
   if(profile.error)return json({error:'No se pudo comprobar la cuenta.'},503);
   if(!profile.data?.active || profile.data.role!=='branch')return json({error:'La cuenta no tiene una sucursal activa.'},403);
  }else if(!cronAuthorized(req.headers.get('x-cron-secret'))){
   return json({error:'Falta x-cron-secret o su valor no coincide.'},401);
  }
  // La base de datos llama con {disponibles:true} en el momento de una
  // entrada: solo se mandan los "ya hay disponible", no el aviso diario.
  if(!test && body?.mensajes===true)return json({todo_bien:true,...await enviarMensajes()});
  if(!test && body?.disponibles===true)return json({todo_bien:true,...await enviarDisponibles()});
  // En la revisión normal (cron) también se mandan, como respaldo.
  const disponibles=test?{}:{...await enviarDisponibles(),...await enviarMensajes()};
  const rows:any[]=[];
  // Leer todas las páginas; no perder dispositivos por el límite de 1000 filas.
  for(let start=0;;start+=500){
   const q=test ? db.from('push_subscriptions').select('*').eq('user_id',uid!).order('endpoint') : db.rpc('push_candidates');
   const r=await q.range(start,start+499);
   if(r.error)return json({error:'No se pudieron consultar los dispositivos. Revisa SQL y permisos.'},503);
   rows.push(...(r.data||[]));if(!r.data || r.data.length<500)break;
  }
  let enviados=0,fallidos=0,omitidos=0,eliminados=0;
  // Límite por ejecución para respetar el tiempo de la Edge Function.
  const selected=rows.slice(0,100);
  for(let start=0;start<selected.length;start+=10){
   await Promise.all(selected.slice(start,start+10).map(async(row)=>{
    let claim:string|null=null;
    const day=row.local_day || localDay(row.tz);
    const kind=test?'test':'daily';
    try{
     if(!endpointAllowed(row.endpoint)){fallidos++;return;}
     if(!test){
      // Comprobar otra vez antes de enviar: pudo llegar un pedido desde la consulta inicial.
      const still=await db!.rpc('push_candidates').eq('endpoint',row.endpoint);
      if(still.error)throw Error('check');
      if(!still.data?.length){omitidos++;return;}
     }
     const reserved=await db!.rpc('push_claim',{p_endpoint:row.endpoint,p_day:day,p_kind:kind});
     if(reserved.error)throw Error('claim');
     claim=reserved.data;
     if(!claim){omitidos++;return;}
     await webpush.sendNotification({endpoint:row.endpoint,keys:{p256dh:row.p256dh,auth:row.auth}},JSON.stringify({
      title:test?'Prueba · Pedido a Almacén':'Pedido a Almacén',
      body:test?'Los avisos están funcionando en este dispositivo.':'Registra tu pedido lo antes posible',
      tag:test?'prueba-pedidos':'pedido-'+day,
      url:appUrl
     }),{TTL:test?300:3600,urgency:'normal',timeout:8000});
     const saved=await db!.from('push_deliveries').update({sent_at:new Date().toISOString()}).eq('endpoint',row.endpoint).eq('local_day',day).eq('kind',kind).eq('claim_id',claim);
     if(saved.error)throw Error('save');
     enviados++;
    }catch(error){
     const code=Number((error as {statusCode?:number}).statusCode);
     if(code===404 || code===410){
      const removed=await db!.from('push_subscriptions').delete().eq('endpoint',row.endpoint);
      if(removed.error)fallidos++;else eliminados++;
     }else{
      fallidos++;
      // No registrar endpoints, tokens, payloads ni mensajes completos del proveedor.
      console.warn('Fallo de envío push. Estado del proveedor:',Number.isFinite(code)?code:'sin código');
     }
    }
   }));
  }
  // Historial mínimo para la deduplicación; limpieza sin exponer datos al navegador.
  await db.from('push_deliveries').delete().lt('local_day',new Date(Date.now()-35*86400000).toISOString().slice(0,10));
  return json({todo_bien:fallidos===0,enviados,fallidos,omitidos,eliminados,pendientes:Math.max(0,rows.length-100),...disponibles});
 }catch{
  return json({todo_bien:false,error:'Error interno al procesar los avisos. Revisa Logs de la función y el SQL de instalación.'},500);
 }
});
