// Devices and their resources are shared only inside the current window or worker.
type Shared = {device:GPUDevice; listeners:Set<()=>void>; valid:boolean};
let current:Promise<Shared>|undefined;
export async function acquireDevice(onLost:()=>void) {
  const request=current??=(async()=>{
    const adapter=await navigator.gpu?.requestAdapter({powerPreference:'low-power'});
    if(!adapter)throw Error('WebGPU adapter unavailable');
    const descriptor:GPUDeviceDescriptor=adapter.features.has('timestamp-query') ? {requiredFeatures:['timestamp-query']} : {};
    const device=await adapter.requestDevice(descriptor).catch(error=>{
      if(!descriptor.requiredFeatures)throw error;
      // Optional feature acquisition must never prevent the core renderer from starting.
      return navigator.gpu.requestAdapter({powerPreference:'low-power'}).then(adapter=>{
        if(!adapter)throw error;
        return adapter.requestDevice();
      });
    });
    const shared:Shared={device,listeners:new Set(),valid:true};
    const notify=()=>{
      if(!shared.valid)return;
      shared.valid=false;
      if(current===request)current=undefined;
      for(const listener of [...shared.listeners])listener();
    };
    void device.lost.then(notify);
    device.addEventListener('uncapturederror',notify);
    return shared;
  })();
  let shared:Shared;
  try{shared=await request;}catch(error){if(current===request)current=undefined;throw error;}
  if(!shared.valid)throw Error('WebGPU device lost during initialization');
  const {device,listeners}=shared;
  const listener=()=>onLost();
  listeners.add(listener);
  return {device,release(){
    if(listeners.delete(listener) && !listeners.size){
      if(current===request)current=undefined;
      shared.valid=false;
      device.destroy();
    }
  }};
}
