const prefix='miles-write-offline-';
const cacheName=prefix+'__VERSION__';
const root=self.registration.scope;
const files=/*FILES*/[];
// Search and voice transcription are opt-in even when users ask for the complete offline application.
const optional=new Set(files.filter(path=>/\/(?:search-(?:engine|ocr)|voice-asr|asr)-/.test(path)).map(path=>new URL(path,root).href));
for(const file of ['cpu.js','gpu.js'])optional.add(new URL('search-v1/'+file,root).href);
const urls=new Set(files.map(path=>new URL(path,root).href).filter(url=>!optional.has(url)));
const shell=new URL('index.html',root).href;
const navigation=new Map([
  [root,shell],[shell,shell],
  ...['open.html','admin.html','settings.html','changes.html'].map(path=>{
    const url=new URL(path,root).href;
    return [url,url];
  })
]);
const hashed=url=>url.startsWith(root+'assets/') && /-[\w-]{8,}\.(?:js|css|woff2)$/.test(url);
const offlinePdf=url=>/\/assets\/(?:pdf-import-|pdf-resources-|pdf\.worker\.|pdfjs-)/.test(url);
const core=[...urls].filter(url=>!offlinePdf(url) &&
  !/\/(?:word\.html|assets\/(?:intelligent-view-|epub-|video-|presentation-import-|word-|word-import-|export-documents-|es-|assistant-xlsx-|jszip\.|LICENSE-|KaTeX_|katex-|canvas-math-renderer-))/.test(url));
const workspace=[...urls].filter(url=>offlinePdf(url) || /\/assets\/(?:KaTeX_|katex-|canvas-math-renderer-)/.test(url));
const inflight=new Map();
async function obtain(cache,url,old=[]){
  const saved=await cache.match(url);
  if(saved)return saved;
  if(!inflight.has(url)){
    inflight.set(url,(async()=>{
      if(hashed(url)){
        for(const prior of old){
          const reused=await prior.match(url);
          if(reused){await cache.put(url,reused);return;}
        }
      }
      // Keep each navigation shell on the same build as its worker, including through a CDN.
      const source=navigation.has(url)?url+'?offline='+cacheName.slice(prefix.length):url;
      const response=await fetch(source,{cache:hashed(url)?'default':'reload',redirect:'error'});
      if(!response.ok || response.status===206)throw Error('Offline asset unavailable');
      if(navigation.has(url) && !(await response.clone().text()).includes('sw-'+cacheName.slice(prefix.length)+'.js')){
        throw Error('Shell version changed');
      }
      await cache.put(url,response);
    })().finally(()=>inflight.delete(url)));
  }
  await inflight.get(url);
  return cache.match(url);
}
async function prepare(cache,list,previous=[]){
  const queue=[...list];
  await Promise.all(Array.from({length:5},async()=>{
    while(queue.length)await obtain(cache,queue.shift(),previous);
  }));
}
const priorNames=async()=>(await caches.keys()).filter(name=>name.startsWith(prefix) && name!==cacheName);
self.addEventListener('install',event=>{
  event.waitUntil((async()=>{
    const cache=await caches.open(cacheName);
    const old=await Promise.all((await priorNames()).map(name=>caches.open(name)));
    await prepare(cache,core,old);
    // Upgrades must not take away offline PDF access or previously installed tools.
    const used=new Set();
    for(const previous of old)for(const req of await previous.keys())used.add(req.url);
    if([...used].some(url=>url.includes('/presentation-import-')) && [...used].some(url=>url.includes('/intelligent-view-')))await prepare(cache,urls,old);
    else if([...used].some(offlinePdf))await prepare(cache,workspace,old);
    await self.skipWaiting();
  })());
});
self.addEventListener('activate',event=>{
  event.waitUntil((async()=>{
    for(const name of await priorNames())await caches.delete(name);
    await self.clients.claim();
  })());
});
self.addEventListener('message',event=>{
  const mode=event.data?.offline;
  if(!['workspace','status','full'].includes(mode))return;
  event.waitUntil((async()=>{
    const port=event.ports[0];
    try{
      const cache=await caches.open(cacheName);
      if(mode!=='status')await prepare(cache,mode==='full'?urls:workspace);
      if(port){
        const have=new Set((await cache.keys()).map(req=>req.url));
        const ready=list=>[...list].every(url=>have.has(url));
        port.postMessage(ready(urls)?'full':ready(workspace) && ready(core)?'workspace':ready(core)?'core':'error');
      }
    }catch{port?.postMessage('error');}
  })());
});
self.addEventListener('fetch',event=>{
  if(event.request.method!=='GET')return;
  const url=new URL(event.request.url);
  url.search='';url.hash='';
  if(event.request.mode==='navigate' && navigation.has(url.href)){
    event.respondWith((async()=>{
      try{
        const fresh=await fetch(event.request);
        if(fresh.ok)return fresh;
      }catch{}
      return (await (await caches.open(cacheName)).match(navigation.get(url.href))) || Response.error();
    })());
    return;
  }
  if(!urls.has(url.href) && !optional.has(url.href))return;
  event.respondWith((async()=>{
    try{
      const response=await obtain(await caches.open(cacheName),url.href);
      if(response)return response;
    }catch{/* Lack of cache space must not break online use. */}
    return fetch(event.request);
  })());
});
