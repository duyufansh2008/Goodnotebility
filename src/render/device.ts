import {readRenderSettings} from './preferences.mjs';
// Devices and their resources are shared only inside the current window or worker.
type Shared = {device:GPUDevice; listeners:Set<()=>void>; valid:boolean; swiftShader:boolean};
let current:Promise<Shared>|undefined;
export async function acquireDevice(onLost:()=>void) {
  const request=current??=(async()=>{
    let adapter=await navigator.gpu?.requestAdapter({powerPreference:'low-power'});
    if(!adapter)throw Error('WebGPU adapter unavailable');
    let device:GPUDevice;
    try{
      const features:GPUFeatureName[]=adapter.features.has('timestamp-query')?['timestamp-query']:[];
      device=await adapter.requestDevice({requiredFeatures:features});
    }catch(error){
      if(!adapter.features.has('timestamp-query'))throw error;
      adapter=await navigator.gpu.requestAdapter({powerPreference:'low-power'});
      if(!adapter)throw error;
      device=await adapter.requestDevice();
    }
    const info=adapter.info;
    const shared:Shared={device,listeners:new Set(),valid:true,swiftShader:(typeof window==='undefined' || readRenderSettings().mode!=='webgpu') && info?.isFallbackAdapter===true && info.architecture==='swiftshader'};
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
  return {device,swiftShader:shared.swiftShader,release(){
    if(listeners.delete(listener) && !listeners.size){
      if(current===request)current=undefined;
      shared.valid=false;
      device.destroy();
    }
  }};
}
