import {powerSaving} from '../app/power';
import {workspacePath} from '../../shared/routes';
import type {GPUStats} from './gpu-work';
import {deviceClass, readRenderSettings, renderVariant} from './preferences.mjs';
import {bins, comparableMetrics, glassBackends, histogramSize, mergeMetrics, paperBackends, reportPath} from '../../shared/report-shape.mjs';

export type Metric=keyof typeof bins;
export type Histograms=Partial<Record<Metric,number[]>>;
type Settings=ReturnType<typeof readRenderSettings>;
export type RenderReport={
  powerSaving?:boolean;mode:Settings['mode']; variant:'previous'|'current'; device:'ipad'|'iphone'|'other';
  paper:string; glass:string; atlas:string; controls:string; build:string; metrics:Histograms;
};
type Batch=RenderReport & {id:string};
type Saved={local:Record<string,RenderReport>; queue:Batch[]; uploaded:number};
export const reportStorage='miles-write-render-report-v1';
const empty=():Saved=>({local:{},queue:[],uploaded:0});

export function readReports():Saved {
  try {
    const saved:Saved={...empty(),...JSON.parse(localStorage.getItem(reportStorage) || '{}')};
    for (const report of Object.values(saved.local)) {
      report.metrics=comparableMetrics(report.build,report.metrics);
    }
    return saved;
  }
  catch {return empty();}
}
export function saveReports(report:Saved) {
  try {localStorage.setItem(reportStorage,JSON.stringify(report));} catch {return;}
  window.dispatchEvent(new Event('write-report-change'));
}

export const recording=typeof window!=='undefined' && readRenderSettings().recording;
// The measured timings stop at the canvas submission or worker acknowledgment.
const pendingInk=new WeakMap<HTMLCanvasElement,{id:string;time:number}>();
export function pencilStarted(canvas:HTMLCanvasElement,id:string,time:number|undefined) {
  if (recording && !document.hidden && time!==undefined) pendingInk.set(canvas,{id,time});
}
export function takePencil(canvas:HTMLCanvasElement,id?:string) {
  if (!recording) return;
  const point=pendingInk.get(canvas);
  if (id && point?.id!==id) return;
  pendingInk.delete(canvas);
  return point;
}
export function pencilDelivered(point:ReturnType<typeof takePencil>) {
  if (point) metric('inkMs',performance.now()-point.time);
}
export function discardPencil(canvas:HTMLCanvasElement) {
  if (recording) pendingInk.delete(canvas);
}

let recentInteraction=-Infinity;
let lastInput=-Infinity;
const quietFrames:number[]=[];
let raf=0, previousFrame=0, flushTimer=0, retryTimer=0, uploading=false;
let lastGroup:ReturnType<typeof group>,groupAt=-Infinity;
const batches=new Map<string,RenderReport>();
function surface(value:string|undefined) {
  return value && glassBackends.includes(value) ? value : 'unknown';
}
function group() {
  const root=document.documentElement.dataset;
  const paper=document.querySelector<HTMLCanvasElement>('canvas.paper.ready')?.dataset.renderer;
  if (!paper || !paperBackends.includes(paper)) return;
  const atlas=powerSaving?"off":surface(document.querySelector<HTMLElement>('.live-lenses:not([hidden])')?.dataset.renderer);
  const {mode}=readRenderSettings();
  return {mode,powerSaving,variant:root.renderVariant==='previous'?'previous' as const:'current' as const,
    device:deviceClass(),paper,glass:powerSaving?"off":surface(root.glassRenderer),atlas,controls:powerSaving?"off":surface(root.sliderRenderer),
    build:root.renderBuild ?? 'development'};
}
const reportKey=(report:RenderReport)=>[report.mode,report.variant,report.device,report.paper,report.glass,report.atlas,report.controls,report.build,report.powerSaving].join('/');
export function metric(key:Metric,value:number) {
  if (!recording || location.pathname!==workspacePath || document.hidden || !Number.isFinite(value) || value<0) return;
  if (!key.endsWith('Fps') && key!=='inkMs' && performance.now()-recentInteraction>750) return;
  const now=performance.now();
  // One set of DOM and storage reads per sample window, even if several GPU
  // measurements and a frame callback arrive together.
  if(now-groupAt>=250 || !lastGroup){lastGroup=group();groupAt=now;}
  const g=lastGroup;
  if (!g) return;
  const id=reportKey(g as RenderReport);
  let report=batches.get(id);
  if (!report) {report={...g,metrics:{}};batches.set(id,report);}
  const edges=bins[key];
  const index=key.endsWith('Fps')?Math.min(edges.length,Math.round(value)):edges.findIndex(edge=>value<=edge);
  const counts=report.metrics[key] ??= Array(edges.length+1).fill(0);
  counts[index<0?edges.length:index]++;
  if (!flushTimer) flushTimer=window.setTimeout(flush,15000);
}

export function flush() {
  clearTimeout(flushTimer);
  flushTimer=0;
  if (!batches.size) return;
  const saved=readReports();
  for (const [key,report] of batches) {
    const old=saved.local[key];
    const metrics=old?.build===report.build?old.metrics:{};
    // Object iteration now preserves last-use order for the comparison UI.
    delete saved.local[key];
    saved.local[key]={...report,metrics:mergeMetrics(metrics,report.metrics)};
    if (readRenderSettings().share && report.build!=='development') {
      saved.queue.push({...report,id:crypto.randomUUID()});
    }
  }
  batches.clear();
  saved.queue=saved.queue.slice(-24);
  const local=Object.entries(saved.local);
  if(local.length>24)saved.local=Object.fromEntries(local.slice(-24));
  saveReports(saved);
  void uploadReports();
}

export async function uploadReports() {
  if (uploading || !readRenderSettings().share || !navigator.onLine) return;
  uploading=true;
  clearTimeout(retryTimer);
  try {
    for (let sent=0;sent<6;sent++) {
      if (!readRenderSettings().share) return;
      const batch=readReports().queue[0];
      if (!batch) return;
      const response=await fetch(reportPath,{method:'POST',credentials:'same-origin',keepalive:true,
        headers:{'Content-Type':'application/json'},body:JSON.stringify(batch)});
      if (response.status!==204 && ![400,413,422].includes(response.status)) break;
      const saved=readReports();
      saved.queue=saved.queue.filter(row=>row.id!==batch.id);
      if (response.status===204) saved.uploaded++;
      saveReports(saved);
    }
  } catch {
    // An offline or interrupted request remains in the bounded local queue.
  } finally {
    uploading=false;
    if (readReports().queue.length && !document.hidden) retryTimer=window.setTimeout(uploadReports,30000);
  }
}

// Count a camera that changed more than once between browser paints only
// once. A short pinch contributes its own interval, without the idle tail.
type RateKey='frameFps'|'navigationFps'|'writingFps';
let showRate:((key:RateKey,fps:number)=>void)|undefined;
export function watchRates(update:typeof showRate){
  showRate=update;
  return ()=>{if(showRate===update)showRate=undefined;};
}
function rateWindow(key:RateKey){
  let start=0,last=0,frames=0;
  function publish(){
    if(frames && last>start){
      const fps=Math.round(1000*frames/(last-start));
      metric(key,fps);
      showRate?.(key,fps);
    }
    start=last;
    frames=0;
  }
  return {
    tick(now:number){
      if(now<=last)return;
      if(last)frames++;
      else start=now;
      last=now;
      if(now-start>=500)publish();
    },
    finish(){
      publish();
      start=last=0;
    }
  };
}
const browserRate=rateWindow('frameFps'),navigationRate=rateWindow('navigationFps'),writingRate=rateWindow('writingFps');
// All callbacks in one rendering opportunity share the document timeline.
// Count the delivered update itself, even when the input ends before tick().
function delivery(rate:ReturnType<typeof rateWindow>){
  if(!recording || !raf || document.hidden || location.pathname!==workspacePath)return;
  const stamp=document.timeline.currentTime;
  if(typeof stamp==='number')rate.tick(stamp);
}
export function navigationDelivered(){delivery(navigationRate);}
export function writingDelivered(){delivery(writingRate);}
export function resetNavigationFps(){navigationRate.finish();}
export function finishWriting(){writingRate.finish();}
function endInteraction(){
  cancelAnimationFrame(raf);
  raf=previousFrame=0;
  lastInput=-Infinity;quietFrames.length=0;
  browserRate.finish();
  navigationRate.finish();
  writingRate.finish();
}
export function finishDiagnostics(){
  if(!recording)return;
  endInteraction();
  recentInteraction=-Infinity;
  groupAt=-Infinity;
  flush();
}

function tick(now:number){
  if(document.hidden || location.pathname!==workspacePath || now-recentInteraction>160 && previousFrame!==0){
    endInteraction();return;
  }
  // Count callbacks between successive inputs. Exclude callbacks after
  // the final event so that an idle tail cannot inflate a short sample.
  quietFrames.push(now);
  if(lastInput!==recentInteraction){
    for(const stamp of quietFrames){
      if(previousFrame && stamp>previousFrame)metric('frameMs',stamp-previousFrame);
      browserRate.tick(stamp);
      previousFrame=stamp;
    }
    quietFrames.length=0;
    lastInput=recentInteraction;
  }
  raf=requestAnimationFrame(tick);
}
function observeInput(event:Event) {
  if (!event.isTrusted || document.hidden || location.pathname!==workspacePath) return;
  const target=event.target;
  if (!(target instanceof Element) || target.closest('button,input,textarea,select') || !target.closest('main')?.querySelector('canvas.paper.ready')) return;
  if (event.type==='pointermove' && !(event as PointerEvent).buttons) return;
  const now=performance.now();
  if(raf && now-recentInteraction>250 && quietFrames.length)endInteraction();
  recentInteraction=now;
  if(!raf)raf=requestAnimationFrame(tick);
}
export function reportPaperGPU(v:GPUStats) {
  if(typeof v.gpuMs==='number')metric('gpuMs',v.gpuMs);
  if(typeof v.queueMs==='number')metric('queueMs',v.queueMs);
  metric('pending',v.submittedDepth??v.pending);
  if(typeof v.uploads==='number')metric('uploadKiB',v.uploads/1024);
  if(typeof v.resident==='number')metric('textureMiB',v.resident/1048576);
  const hits=v.hits??0,misses=v.misses??0;
  if (hits+misses>0) metric('cachePercent',100*hits/(hits+misses));
}
function gpuSample(event:Event) {
  const v=(event as CustomEvent).detail;
  if (v.layer==='paper') reportPaperGPU(v);
}
export function startDiagnostics() {
  document.documentElement.dataset.renderVariant??=renderVariant();
  document.documentElement.dataset.renderBuild??='development';
  if (recording) {
    for (const type of ['pointerdown','pointermove','touchstart','touchmove','wheel']) {
      window.addEventListener(type,observeInput,{capture:true,passive:true});
    }
    window.addEventListener('write-gpu-metrics',gpuSample);
    window.addEventListener('pagehide',finishDiagnostics);
    document.addEventListener('visibilitychange',()=>{if(document.hidden)finishDiagnostics();else void uploadReports();});
  }
  window.addEventListener('online',()=>void uploadReports());
  void uploadReports();
}
export const sampleCount=(report:RenderReport)=>histogramSize(report.metrics.inkMs??[]);
