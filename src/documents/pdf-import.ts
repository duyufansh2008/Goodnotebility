import {cacheBudget} from '../render/cache-budget';
import {tr} from '../locales/i18n.ts';
import { getDocument, GlobalWorkerOptions } from 'pdfjs-dist/legacy/build/pdf.mjs';
import worker from 'pdfjs-dist/legacy/build/pdf.worker.min.mjs?url';
import type { PDFPageProxy } from 'pdfjs-dist/types/src/display/api';
import { bitmap, fileBytes, readData } from './local-media';
import { pdfPageLimit, type DocumentPage } from './documents';

GlobalWorkerOptions.workerSrc=worker;
const assets=new URL(import.meta.env.DEV?'/node_modules/pdfjs-dist/':'./assets/pdfjs-5.4.624/',document.baseURI).href;
class CharacterMaps {
  async fetch({name}:{name:string}){
    const {resource}=await import('./pdf-resources');
    return {cMapData:resource('cmaps',name+'.bcmap'),isCompressed:true};
  }
}
class StandardFonts {
  async fetch({filename}:{filename:string}){
    return (await import('./pdf-resources')).resource('standard_fonts',filename);
  }
}
export function openPdf(data:Uint8Array<ArrayBuffer>){
  return getDocument({data,isEvalSupported:false,useWasm:false,
    enableXfa:false,enableHWA:false,stopAtErrors:true,useWorkerFetch:false,
    CMapReaderFactory:CharacterMaps,StandardFontDataFactory:StandardFonts,wasmUrl:assets+'wasm/'});
}

async function paintPage(page:PDFPageProxy,signal?:AbortSignal){
  signal?.throwIfAborted();
  const view=page.getViewport({scale:1});
  const canvas=bitmap(view.width,view.height);
  const task=page.render({canvas,viewport:view,transform:[canvas.width/view.width,0,0,canvas.height/view.height,0,0],background:'white'});
  const cancel=()=>task.cancel();
  signal?.addEventListener('abort',cancel,{once:true});
  try{
    await task.promise;
    return canvas;
  }catch(error){
    canvas.width=canvas.height=1;
    throw error;
  }finally{
    signal?.removeEventListener('abort',cancel);
    page.cleanup();
  }
}

// Serialization is for saved previews, assistant input and export only.
async function encoded(canvas:HTMLCanvasElement){
    const image=await new Promise<Blob>((resolve,reject)=>canvas.toBlob(blob=>blob?resolve(blob):reject(Error(tr("无法生成 PDF 页图"))),'image/jpeg',.94));
    return readData(image);
}

export async function pdfPages(file:File, progress:(value:string)=>void,preview=false) {
  const task=openPdf(new Uint8Array(await file.arrayBuffer()));
  const pages:DocumentPage[]=[];
  try {
    const pdf=await task.promise;
    if(!preview && pdf.numPages>pdfPageLimit)throw Error(tr("PDF 超过 ")+pdfPageLimit+tr(" 页，请拆分后导入"));
    for(let i=1;i<=(preview?Math.min(2,pdf.numPages):pdf.numPages);i++){
      progress(tr("正在打开 PDF · ")+i+' / '+pdf.numPages);
      const page=await pdf.getPage(i),view=page.getViewport({scale:1}),{width,height}=view;
      if(Math.min(width,height)<.01 || Math.max(width,height)>32768)throw Error(tr("PDF 页面尺寸超出范围"));
      const [x,y]=view.convertToPdfPoint(0,height);
      const [r,s]=view.convertToPdfPoint(width,height),[t,u]=view.convertToPdfPoint(0,0);
      const metadata:DocumentPage={width,height,pdfMatrix:[r-x,s-y,t-x,u-y,x,y]};
      if(preview){
        const canvas=await paintPage(page);
        try{metadata.image=await encoded(canvas);}
        finally{canvas.width=canvas.height=1;}
      }
      else page.cleanup();
      pages.push(metadata);
    }
    return pages;
  } catch(e) {
    if((e as Error).name==='PasswordException')throw Error(tr("请先在本机解锁 PDF，再导入"));
    throw e;
  } finally {await task.destroy();}
}

// PDF.js parses the source in its worker. Keep the visible canvas and the
// recently detached pages, without JPEG, Base64 or a second decoded copy.
const recent:{index:number;canvas:HTMLCanvasElement}[]=[];
let opened:{source:string;task:ReturnType<typeof openPdf>}|undefined;
let idle:ReturnType<typeof setTimeout>;
let queue=Promise.resolve();
export function pageSurface(source:string,index:number,signal?:AbortSignal){
  const render=async()=>{
    signal?.throwIfAborted();
    clearTimeout(idle);
    try{
      if(opened?.source!==source){
        recent.length=0;
        await opened?.task.destroy();opened=undefined;
        signal?.throwIfAborted();
        opened={source,task:openPdf(fileBytes(source))};
      }
      const hit=recent.findIndex(p=>p.index===index);
      if(hit>=0){
        const [page]=recent.splice(hit,1);recent.push(page);
        return page.canvas;
      }
      const pdf=await opened.task.promise;
      signal?.throwIfAborted();
      const page=await pdf.getPage(index+1);
      const canvas=await paintPage(page,signal);
      signal?.throwIfAborted();
      recent.push({index,canvas});
      while(recent.length>8 || recent.reduce((n,p)=>n+p.canvas.width*p.canvas.height,0)>cacheBudget.pages*512*512)recent.shift();
      return canvas;
    }finally{
      idle=setTimeout(()=>{
        const old=opened;opened=undefined;
        void old?.task.destroy().catch(()=>{});
        recent.length=0;
      },30000);
    }
  };
  const result=queue.then(render);
  queue=result.then(()=>{},()=>{});
  return result;
}
export async function renderPdfPage(source:string,index:number,signal?:AbortSignal){
  return encoded(await pageSurface(source,index,signal));
}
