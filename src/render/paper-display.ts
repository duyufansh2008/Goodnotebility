import type { InkItem, Stroke } from '../ink';
import type { Scene } from '../scene';
import type { renderPaper } from './paper';
import type { PaperReply, PaperRequest } from './paper-frame';

type Draw=Awaited<ReturnType<typeof renderPaper>>['draw'];
type Display={canvas:HTMLCanvasElement;name:'webgpu'|'webgpu-worker';busy:boolean;draw:Draw;close:()=>void};
function workerPaper(scene:Scene,lost:()=>void,drawn:()=>void):Promise<Display>{
  return new Promise((resolve,reject)=>{
    const canvas=document.createElement('canvas');
    const destination=canvas.getContext('bitmaprenderer');
    if(!destination)throw Error('Bitmap presentation unavailable');
    const worker=new Worker(new URL('./paper.worker.ts',import.meta.url),{type:'module',name:'write-paper'});
    const edits=new Map<string,InkItem|null>();
    let ready=false,closed=false,previous:Stroke|undefined,offset=0;
    const changed=(id:string,item:InkItem|null)=>{edits.set(id,item);};
    const post=(data:PaperRequest)=>worker.postMessage(data);
    const close=()=>{
      if(closed)return;
      closed=true;clearTimeout(timer);worker.terminate();canvas.remove();edits.clear();
      if(scene.onEdit===changed)scene.onEdit=undefined;
    };
    const fail=()=>{if(closed)return;close();if(ready)lost();else reject(Error('Paper worker unavailable'));};
    let timer=setTimeout(fail,8000);
    const display:Display={canvas,name:'webgpu-worker',busy:false,close,
      draw(_scene,camera,dpr,w,h,dirty,damage,stroke,predicted,reset){
        const from=stroke && previous===stroke ? offset : 0;
        const samples=stroke && {...stroke,points:stroke.points.slice(from)};
        post({frame:{camera,dpr,w,h,dirty,damage,stroke:samples,offset:from,predicted,reset,edits:[...edits]}});
        edits.clear();previous=stroke;offset=stroke?.points.length??0;
        display.busy=true;timer=setTimeout(fail,8000);
      }
    };
    worker.onerror=e=>{e.preventDefault();fail();};
    worker.onmessageerror=fail;
    worker.onmessage=({data}:MessageEvent<PaperReply>)=>{
      clearTimeout(timer);
      if(data==='failed'){fail();return;}
      if(data==='ready'){
        for(const [id,entry] of scene.entries)changed(id,entry.stroke);
        scene.onEdit=changed;ready=true;resolve(display);
      }else{
        try{
          if(canvas.width!==data.width)canvas.width=data.width;
          if(canvas.height!==data.height)canvas.height=data.height;
          destination.transferFromImageBitmap(data);
          display.busy=false;drawn();
        }catch{fail();}finally{data.close();}
      }
    };
    try{post('init');}catch{fail();}
  });
}
export async function openPaper(scene:Scene,lost:()=>void,drawn:()=>void):Promise<Display>{
  if(typeof Worker!=='undefined' && typeof OffscreenCanvas!=='undefined'){
    try{return await workerPaper(scene,lost,drawn);}catch{/* Try this window's adapter. */}
  }
  const {renderPaper}=await import('./paper');
  const canvas=document.createElement('canvas');
  let work:HTMLCanvasElement|OffscreenCanvas=canvas;
  if(typeof OffscreenCanvas!=='undefined' && typeof canvas.transferControlToOffscreen==='function')work=canvas.transferControlToOffscreen();
  let renderer:Awaited<ReturnType<typeof renderPaper>>;
  try{renderer=await renderPaper(work,lost);}catch(error){if(work===canvas)throw error;work=document.createElement('canvas');renderer=await renderPaper(work,lost);}
  if(work instanceof HTMLCanvasElement){
    // Some Safari versions expose WebGPU only on DOM canvases. Retain their swap-chain image for glass sampling.
    const output=document.createElement('canvas'),context=output.getContext('2d')!,source=work;
    return {canvas:output,name:'webgpu',busy:false,close(){renderer.close();output.remove();},draw(...args){
      renderer.draw(...args);
      if(output.width!==source.width)output.width=source.width;
      if(output.height!==source.height)output.height=source.height;
      const {x,y,right,bottom}=args[6],w=right-x,h=bottom-y;
      if(w>0 && h>0){context.clearRect(x,y,w,h);context.drawImage(source,x,y,w,h,x,y,w,h);}
    }};
  }
  return {canvas,name:'webgpu',busy:false,draw:renderer.draw,close(){renderer.close();canvas.remove();}};
}
