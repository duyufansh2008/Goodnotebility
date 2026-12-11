import {tr} from './i18n.ts';
import { getDocument, GlobalWorkerOptions } from 'pdfjs-dist/legacy/build/pdf.mjs';
import worker from 'pdfjs-dist/legacy/build/pdf.worker.min.mjs?url';
import type { PDFPageProxy } from 'pdfjs-dist/types/src/display/api';
import { bitmap, pdfBytes, readData } from './local-media';
import { pageLimit, type DocumentPage } from './documents';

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
function openPdf(data:Uint8Array<ArrayBuffer>){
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
    const image=await new Promise<Blob>((resolve,reject)=>canvas.toBlob(blob=>blob?resolve(blob):reject(Error(tr("无法生成 PDF 页图"))),'image/jpeg',.94));
    return await readData(image);
  }finally{
    signal?.removeEventListener('abort',cancel);
    canvas.width=canvas.height=1;page.cleanup();
  }
}

export async function pdfPages(file:File, progress:(value:string)=>void,preview=false) {
  const task=openPdf(new Uint8Array(await file.arrayBuffer()));
  const pages:DocumentPage[]=[];
  try {
    const pdf=await task.promise;
    if(!preview && pdf.numPages>pageLimit)throw Error(tr("PDF 超过 ")+pageLimit+tr(" 页，请拆分后导入"));
    for(let i=1;i<=(preview?Math.min(2,pdf.numPages):pdf.numPages);i++){
      progress(tr("正在打开 PDF · ")+i+' / '+pdf.numPages);
      const page=await pdf.getPage(i),view=page.getViewport({scale:1}),{width,height}=view;
      if(Math.min(width,height)<.01 || Math.max(width,height)>32768)throw Error(tr("PDF 页面尺寸超出范围"));
      const [x,y]=view.convertToPdfPoint(0,height);
      const [r,s]=view.convertToPdfPoint(width,height),[t,u]=view.convertToPdfPoint(0,0);
      const metadata:DocumentPage={width,height,pdfMatrix:[r-x,s-y,t-x,u-y,x,y]};
      if(preview)metadata.image=await paintPage(page);
      else page.cleanup();
      pages.push(metadata);
    }
    return pages;
  } catch(e) {
    if((e as Error).name==='PasswordException')throw Error(tr("请先在本机解锁 PDF，再导入"));
    throw e;
  } finally {await task.destroy();}
}

// Rasterize one page at a time, including across documents. Rapid scrolling cancels obsolete work
// before it allocates a canvas. Saved boards need only the source PDF and its page geometry.
const recent:{source:string;index:number;image:string}[]=[];
let queue=Promise.resolve();
let opened:{source:string;task:ReturnType<typeof openPdf>}|undefined;
let idle:ReturnType<typeof setTimeout>;
export function renderPdfPage(source:string,index:number,signal?:AbortSignal):Promise<string>{
  const render=async()=>{
    signal?.throwIfAborted();
    const hit=recent.findIndex(p=>p.source===source && p.index===index);
    if(hit>=0){const [page]=recent.splice(hit,1);recent.push(page);return page.image;}
    clearTimeout(idle);
    try{
      if(opened?.source!==source){
        await opened?.task.destroy();opened=undefined;
        signal?.throwIfAborted();
        opened={source,task:openPdf(pdfBytes(source))};
      }
      const pdf=await opened.task.promise;
      signal?.throwIfAborted();
      const page=await pdf.getPage(index+1);
      const image=await paintPage(page,signal);
      signal?.throwIfAborted();
      recent.push({source,index,image});
      while(recent.length>6 || recent.reduce((n,p)=>n+p.image.length,0)>16*1024*1024)recent.shift();
      return image;
    }finally{
      idle=setTimeout(()=>{const old=opened;opened=undefined;void old?.task.destroy().catch(()=>{});recent.length=0;},30000);
    }
  };
  const result=queue.then(render);
  queue=result.then(()=>{},()=>{});
  return result;
}
