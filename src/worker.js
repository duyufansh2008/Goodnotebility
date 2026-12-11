const prefix='miles-write-offline-';
const cacheName=prefix+'__VERSION__';
const root=self.registration.scope;
const files=/*FILES*/[];
const urls=files.map(path=>new URL(path,root).href);
const shell=new URL('index.html',root).href;
const navigation=new Map([
  [root,shell],[shell,shell],
  ...['open.html','admin.html','settings.html','changes.html'].map(path=>{
    const url=new URL(path,root).href;
    return [url,url];
  })
]);
self.addEventListener('install',event=>{
  event.waitUntil(caches.open(cacheName).then(cache=>cache.addAll(urls.map(url=>new Request(url,{cache:'reload'})))).then(()=>self.skipWaiting()));
});
self.addEventListener('activate',event=>{
  event.waitUntil((async()=>{
    for(const name of await caches.keys())if(name.startsWith(prefix) && name!==cacheName)await caches.delete(name);
    await self.clients.claim();
  })());
});
self.addEventListener('fetch',event=>{
  if(event.request.method!=='GET')return;
  const url=new URL(event.request.url);
  url.search='';url.hash='';
  if(event.request.mode==='navigate' && navigation.has(url.href)){
    event.respondWith((async()=>{
      try {
        const fresh=await fetch(event.request);
        if(fresh.ok)return fresh;
      } catch {}
      const saved=await (await caches.open(cacheName)).match(navigation.get(url.href));
      return saved || Response.error();
    })());
    return;
  }
  const key=url.href===root?shell:url.href;
  if(!urls.includes(key))return;
  event.respondWith(caches.open(cacheName).then(async cache=>(await cache.match(key)) || fetch(event.request)));
});
