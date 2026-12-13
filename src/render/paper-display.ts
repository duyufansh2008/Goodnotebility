import {language} from '../locales/i18n';
import type { InkItem, Stroke } from '../ink/ink';
import type { Scene, TileAddress } from '../canvas/scene';
import type { renderPaper } from './paper';
import { paperQueueLimit, type PaperReply, type PaperRequest } from './paper-frame';
import { detailedRendering } from './pacing';
import type { GPUStats } from './gpu-work';

type Draw=Awaited<ReturnType<typeof renderPaper>>['draw'];
type Display={warm?:(address:TileAddress)=>boolean;canvas:HTMLCanvasElement;name:'webgpu'|'webgpu-worker';busy:boolean;pending:number;draw:Draw;close:()=>void};
function workerPaper(scene:Scene,viewVersion:()=>number,lost:()=>void,drawn:(elapsed:number,cpuMs:number,current:boolean)=>void,completed:(timing:GPUStats)=>void):Promise<Display>{
  return new Promise((resolve,reject)=>{
    const canvas=document.createElement('canvas');
    const output=new OffscreenCanvas(1,1);
    const context=canvas.getContext('2d')!;
    let width=0,height=0,warming=false;
    const worker=new Worker(new URL('./paper.worker.ts',import.meta.url),{type:'module',name:'write-paper'});
    const edits=new Map<string,InkItem|null>();
    let ready=false,closed=false,previous:Stroke|undefined,offset=0,submitted=0;
    const changed=(id:string,item:InkItem|null)=>{edits.set(id,item);};
    const post=(data:PaperRequest,transfer:Transferable[]=[])=>worker.postMessage(data,transfer);
    const close=()=>{
      if(closed)return;
      closed=true;clearTimeout(timer);clearTimeout(stalled);worker.terminate();canvas.remove();edits.clear();
      if(scene.onEdit===changed)scene.onEdit=undefined;
    };
    const fail=()=>{if(closed)return;close();if(ready)lost();else reject(Error('Paper worker unavailable'));};
    let timer=setTimeout(fail,8000),stalled:ReturnType<typeof setTimeout>|undefined;
    const display:Display={canvas,name:'webgpu-worker',busy:false,pending:0,close,
      warm(tile){
        if(display.busy || edits.size || closed || warming)return false;
        warming=true;
        post({tile,revision:scene.revision});
        return true;
      },
      draw(_scene,camera,dpr,w,h,dirty,damage,stroke,predicted,reset){
        const from=stroke && previous===stroke ? offset : 0;
        const samples=stroke && {...stroke,points:stroke.points.slice(from)};
        submitted=performance.now();
        width=w;height=h;
        post({frame:{version:viewVersion(),camera,dpr,w,h,dirty,damage,stroke:samples,offset:from,predicted,reset,edits:[...edits]}});
        edits.clear();previous=stroke;offset=stroke?.points.length??0;
        display.busy=true;timer=setTimeout(fail,8000);
      }
    };
    worker.onerror=e=>{e.preventDefault();fail();};
    worker.onmessageerror=fail;
    worker.onmessage=({data}:MessageEvent<PaperReply>)=>{
      if(closed){
        if(typeof data==='object' && data.type==='drawn')data.patch?.close();
        if(typeof data==='object' && data.type==='tile')data.image?.close();
        return;
      }
      if(typeof data==='object' && data.type==='tile'){
        warming=false;
        if(data.image){
          try{if(data.revision===scene.revision)scene.cacheBitmap(data.address,data.image);}
          finally{data.image.close();}
        }
        return;
      }
      if(typeof data==='object' && data.type==='capacity'){
        clearTimeout(stalled);stalled=undefined;
        display.pending=data.timing.pending;
        completed(data.timing);
        return;
      }
      clearTimeout(timer);
      if(data==='failed'){fail();return;}
      if(data==='ready'){
        for(const [id,entry] of scene.entries)changed(id,entry.stroke);
        scene.onEdit=changed;ready=true;resolve(display);
      }else{
        const current=data.version===viewVersion();
        if(data.patch){
          try{
            if(current){
              if(canvas.width!==width)canvas.width=width;
              if(canvas.height!==height)canvas.height=height;
              context.clearRect(data.x,data.y,data.patch.width,data.patch.height);
              context.drawImage(data.patch,data.x,data.y);
            }
          }catch{fail();return;}
          finally{data.patch.close();}
        }
        display.busy=false;
        display.pending=data.pending;
        if(data.pending>=paperQueueLimit)stalled??=setTimeout(fail,8000);
        drawn(performance.now()-submitted,data.cpuMs,current);
      }
    };
    try{post({output,language,detailed:detailedRendering},[output]);}catch{fail();}
  });
}
export async function openPaper(scene:Scene,viewVersion:()=>number,lost:()=>void,drawn:(elapsed:number,cpuMs:number,current:boolean)=>void,completed:(timing:GPUStats)=>void):Promise<Display>{
  if(typeof Worker!=='undefined' && typeof OffscreenCanvas!=='undefined'){
    try{return await workerPaper(scene,viewVersion,lost,drawn,completed);}catch{/* Try this window's adapter. */}
  }
  const {renderPaper}=await import('./paper');
  const canvas=document.createElement('canvas');
  const renderer=await renderPaper(canvas,lost,detailedRendering,completed);
  return {canvas,name:'webgpu',busy:false,get pending(){return renderer.pending;},draw:renderer.draw,close(){renderer.close();canvas.remove();}};
}
