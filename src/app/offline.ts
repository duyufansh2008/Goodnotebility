export type OfflineState='core'|'workspace'|'full'|'error';
export function offlineFiles(mode:'full'|'status'|'workspace'):Promise<OfflineState>{
  return new Promise(resolve=>{
    const worker=navigator.serviceWorker?.controller;
    if(!worker){resolve('error');return;}
    const {port1,port2}=new MessageChannel();
    const finish=(value:OfflineState)=>{clearTimeout(timeout);port1.close();resolve(value);};
    const timeout=setTimeout(()=>finish('error'),mode==='status'?5000:180000);
    port1.onmessage=e=>finish(e.data);
    try{worker.postMessage({offline:mode},[port2]);}catch{finish('error');}
  });
}
