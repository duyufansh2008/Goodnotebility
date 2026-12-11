// The window shares one device for paper and sliders. The glass worker has its own realm.
type Shared = {device:GPUDevice; listeners:Set<()=>void>};
let current:Promise<Shared>|undefined;
export async function acquireDevice(onLost:()=>void) {
  const request=current??=(async()=>{
    const adapter=await navigator.gpu?.requestAdapter({powerPreference:'low-power'});
    if(!adapter)throw Error('WebGPU adapter unavailable');
    const device=await adapter.requestDevice();
    const listeners=new Set<()=>void>();
    const notify=()=>{for(const listener of [...listeners])listener();};
    void device.lost.then(notify);
    device.addEventListener('uncapturederror',notify);
    return {device,listeners};
  })();
  let shared:Shared;
  try{shared=await request;}catch(error){if(current===request)current=undefined;throw error;}
  const {device,listeners}=shared;
  // Each lease is separate even when two views supply the same callback.
  const listener=()=>onLost();
  listeners.add(listener);
  return {device,release(){
    if(listeners.delete(listener) && !listeners.size){
      if(current===request)current=undefined;
      device.destroy();
    }
  }};
}
