import type { WorkTiming } from './pacing';

declare const GPUBufferUsage:{QUERY_RESOLVE:number; COPY_SRC:number; COPY_DST:number; MAP_READ:number};
declare const GPUMapMode:{READ:number};

export type GPUStats=WorkTiming & { submittedDepth?:number; uploads?:number; allocated?:number; resident?:number; hits?:number; misses?:number };

// Queue completion is an asynchronous capacity signal. Timestamp ranges measure execution
// from the first to the last render pass, independently of the queue and JS submission timings.
export function gpuWork(device:GPUDevice,detailed:boolean,completed:(timing:GPUStats)=>void){
  let pending=0,frames=0,closed=false;
  let query:{set:GPUQuerySet;resolve:GPUBuffer;read:GPUBuffer;mapping:boolean}|undefined;
  if(device.features.has('timestamp-query')){
    query={set:device.createQuerySet({type:'timestamp',count:2}),
      resolve:device.createBuffer({size:16,usage:GPUBufferUsage.QUERY_RESOLVE|GPUBufferUsage.COPY_SRC}),
      read:device.createBuffer({size:16,usage:GPUBufferUsage.COPY_DST|GPUBufferUsage.MAP_READ}),mapping:false};
  }
  return {
    get pending(){return pending;},
    frame(track=true){
      const sampled=track && query && !query.mapping && frames++%(detailed?4:32)===0 ? query : undefined;
      const encoder=device.createCommandEncoder();
      let first=true;
      return {
        encoder,
        pass(descriptor:GPURenderPassDescriptor,last=false){
          if(sampled && (first || last))descriptor.timestampWrites={querySet:sampled.set,
            ...(first && {beginningOfPassWriteIndex:0}),...(last && {endOfPassWriteIndex:1})};
          first=false;
          return encoder.beginRenderPass(descriptor);
        },
        submit(stats?:GPUStats,complete=completed){
          if(sampled){
            encoder.resolveQuerySet(sampled.set,0,2,sampled.resolve,0);
            encoder.copyBufferToBuffer(sampled.resolve,0,sampled.read,0,16);
          }
          const start=performance.now();
          device.queue.submit([encoder.finish()]);
          if(!track)return;
          const submitMs=performance.now()-start;
          pending++;
          const depth=pending;
          const gpu=sampled && (()=>{
            sampled.mapping=true;
            return sampled.read.mapAsync(GPUMapMode.READ).then(()=>{
              const [a,b]=new BigUint64Array(sampled.read.getMappedRange());
              sampled.read.unmap();
              if(b>a)return Number(b-a)/1e6;
            }).catch(()=>undefined).finally(()=>{sampled.mapping=false;});
          })();
          void device.queue.onSubmittedWorkDone().then(async()=>{
            const queueMs=performance.now()-start-submitMs;
            const gpuMs=await gpu;
            pending--;
            if(!closed)complete({...stats,pending,queueMs,submitMs,submittedDepth:depth,...(gpuMs!==undefined && {gpuMs})});
          },()=>{
            pending--;
            if(!closed)complete({...stats,pending,submitMs});
          });
        }
      };
    },
    close(){
      closed=true;
      if(query){query.set.destroy();query.resolve.destroy();query.read.destroy();}
    }
  };
}
