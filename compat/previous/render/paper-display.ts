import {language} from '../locales/i18n';
import type { InkItem, Stroke } from '../ink/ink';
import type { Scene } from '../canvas/scene';
import type { renderPaper } from './paper';
import type { PaperReply, PaperRequest } from './paper-frame';

import {recording,reportPaperGPU} from './diagnostics';
type Draw=Awaited<ReturnType<typeof renderPaper>>['draw'];
type Display={canvas:HTMLCanvasElement;name:'webgpu'|'webgpu-worker';busy:boolean;draw:Draw;close:()=>void};
function workerPaper(scene:Scene,lost:()=>void,drawn:(elapsed:number)=>void):Promise<Display>{
  return new Promise((resolve,reject)=>{
    const canvas=document.createElement('canvas');
    const output=canvas.transferControlToOffscreen();
    const worker=new Worker(new URL('./paper.worker.ts',import.meta.url),{type:'module',name:'write-paper'});
    const edits=new Map<string,InkItem|null>();
    let ready=false,closed=false,previous:Stroke|undefined,offset=0,submitted=0;
    const changed=(id:string,item:InkItem|null)=>{edits.set(id,item);};
    const post=(data:PaperRequest,transfer:Transferable[]=[])=>worker.postMessage(data,transfer);
    const close=()=>{
      if(closed)return;
      closed=true;clearTimeout(timer);worker.terminate();canvas.remove();edits.clear();
      if(scene.onEdit===changed)scene.onEdit=undefined;
    };
    const fail=()=>{if(closed)return;close();if(ready)lost();else reject(Error('Paper worker unavailable'));};
    let timer=setTimeout(fail,8000);
    const display:Display={canvas,name:'webgpu-worker',busy:false,close,
      draw(scene,camera,dpr,w,h,dirty,damage,stroke,predicted,reset){
        const from=stroke && previous===stroke ? offset : 0;
        const samples=stroke && {...stroke,points:stroke.points.slice(from)};
        submitted=performance.now();
        post({frame:{quality:scene.tileQuality,camera,dpr,w,h,dirty,damage,stroke:samples,offset:from,predicted,reset,edits:[...edits]}});
        edits.clear();previous=stroke;offset=stroke?.points.length??0;
        display.busy=true;timer=setTimeout(fail,8000);
      }
    };
    worker.onerror=e=>{e.preventDefault();fail();};
    worker.onmessageerror=fail;
    worker.onmessage=({data}:MessageEvent<PaperReply>)=>{
      if(typeof data==='object'){reportPaperGPU(data.timing);return;}
      clearTimeout(timer);
      if(data==='failed'){fail();return;}
      if(data==='ready'){
        for(const [id,entry] of scene.entries)changed(id,entry.stroke);
        scene.onEdit=changed;ready=true;resolve(display);
      }else{
        display.busy=false;
        drawn(performance.now()-submitted);
      }
    };
    try{post({output,language,detailed:recording},[output]);}catch{fail();}
  });
}
export async function openPaper(scene:Scene,lost:()=>void,drawn:(elapsed:number)=>void):Promise<Display>{
  if(typeof Worker!=='undefined' && typeof OffscreenCanvas!=='undefined'){
    try{return await workerPaper(scene,lost,drawn);}catch{/* Try this window's adapter. */}
  }
  const {renderPaper}=await import('./paper');
  const canvas=document.createElement('canvas');
  const renderer=await renderPaper(canvas,lost,recording,reportPaperGPU);
  return {canvas,name:'webgpu',busy:false,draw:renderer.draw,close(){renderer.close();canvas.remove();}};
}
