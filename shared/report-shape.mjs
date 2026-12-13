// The client sends bounded histograms. The same bins allow merging across sessions.
const time=[1,2,4,6,8,10,12,16,20,24,33,42,50,67,83,100,133,167,250,500,1000,2000];
const legacyFps=[5,10,15,20,24,30,40,45,50,55,60,72,80,90,100,110,120,144,165,240];
const fps=Array.from({length:241},(_,i)=>i);
export const bins={
  inkMs:time,frameMs:time,cpuMs:time,gpuMs:time,queueMs:time,
  frameFps:fps,navigationFps:fps,writingFps:fps,
  pending:[0,1,2,3,4,6,8,16,32],
  uploadKiB:[0,4,16,32,64,128,256,512,1024,2048,4096,8192,16384,65536],
  textureMiB:[0,.25,.5,1,2,4,8,16,24,32,48,64,96,128,256,512],
  cachePercent:[0,25,50,75,90,95,99,100]
};
export const modes=['auto','previous','webgpu'];
export const variants=['previous','current'];
export const devices=['ipad','iphone','other'];
export const paperBackends=['canvas2d','webgpu','webgpu-worker'];
export const glassBackends=['off','unknown','webgpu','webgpu-worker','webgl2','css','canvas2d'];
export const reportPath='/write/api/render-performance';
export const histogramSize=histogram=>histogram.reduce((total,value)=>total+value,0);
export function edgesFor(key,counts) {
  return bins[key]===fps && counts.length===legacyFps.length+1 ? legacyFps : bins[key];
}
export function percentile(histogram,key,fraction) {
  const total=histogramSize(histogram);
  if (!total) return null;
  const edges=edgesFor(key,histogram);
  let target=Math.ceil(total*fraction);
  for (let i=0;i<histogram.length;i++) {
    target-=histogram[i];
    if (target<=0) return {value:edges[Math.min(i,edges.length-1)],overflow:i===edges.length};
  }
  return null;
}
export function mergeMetrics(into,source) {
  for (const [key,values] of Object.entries(source)) {
    const counts=into[key] ??= Array(values.length).fill(0);
    for (let i=0;i<values.length;i++) counts[i]+=values[i];
  }
  return into;
}

// This production build reported cumulative GPU counters as per-submission samples.
export function comparableMetrics(build,metrics) {
  if(build!=='index-ByY6bSrq')return metrics;
  const valid={...metrics};
  delete valid.uploadKiB;
  delete valid.cachePercent;
  return valid;
}
