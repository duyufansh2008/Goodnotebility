import {previewEdge,largeRequest,unavailable,uploadLimit,withPdf} from './assistant-pages';
import {imageOf,importDocument,pageImage} from '../documents/local-media';
import type {DocumentItem} from '../documents/documents';

export async function previewImage(source:string,overlay?:HTMLCanvasElement,maxEdge=1200){
  const img=await imageOf(source);
  const scale=Math.min(1,maxEdge/Math.max(img.naturalWidth,img.naturalHeight));
  const c=document.createElement('canvas');
  c.width=Math.max(1,Math.round(img.naturalWidth*scale));c.height=Math.max(1,Math.round(img.naturalHeight*scale));
  try{
    const ctx=c.getContext('2d')!;
    ctx.fillStyle='white';ctx.fillRect(0,0,c.width,c.height);
    ctx.drawImage(img,0,0,c.width,c.height);
    if(overlay)ctx.drawImage(overlay,0,0,c.width,c.height);
    return c.toDataURL('image/jpeg',.76);
  }finally{c.width=c.height=1;}
}
export async function previewPages(doc:DocumentItem) {
  const result:string[]=[];
  for(let index=0;index<Math.min(2,doc.pages.length);index++){
    result.push(await previewImage(await pageImage(doc,index)));
  }
  return result;
}
export async function readAttachment(file:File){
  const doc=await importDocument(file,()=>{},true);
  return {name:doc.name,pages:await previewPages(doc),file,kind:doc.kind};
}

export async function attachmentPages(attachment:Awaited<ReturnType<typeof readAttachment>>,pages:number[],signal:AbortSignal){
  const {file,kind}=attachment;
  if(!pages.length || kind==='image')return attachment.pages.slice();
  if(pages.every(p=>p<=attachment.pages.length))return pages.map(p=>attachment.pages[p-1]);
  const result:string[]=[],edge=previewEdge(pages.length);
  let size=0;
  function add(image:string){
    if((size+=image.length)>uploadLimit)throw largeRequest();
    result.push(image);
  }
  if(kind==='pdf'){
    await withPdf(new Uint8Array(await file.arrayBuffer()),signal,async pdf=>{
      if(pages.some(p=>p>pdf.numPages))throw unavailable();
      for(const n of pages){
        signal.throwIfAborted();
        const page=await pdf.getPage(n),canvas=document.createElement('canvas');
        try{
          const {width,height}=page.getViewport({scale:1});
          const viewport=page.getViewport({scale:edge/Math.max(width,height)});
          canvas.width=Math.ceil(viewport.width);canvas.height=Math.ceil(viewport.height);
          await page.render({canvas,viewport,background:'white'}).promise;
          add(canvas.toDataURL('image/jpeg',.76));
        }finally{page.cleanup();canvas.width=canvas.height=1;}
      }
    });
  }else{
    const doc=await importDocument(file,()=>{});
    for(const n of pages){
      signal.throwIfAborted();
      if(!doc.pages[n-1])throw unavailable();
      add(await previewImage(await pageImage(doc,n-1,signal),undefined,edge));
    }
  }
  return result;
}

export function genericName(name:string){
  const stem=(name || '').trim().replace(/\.(?:pdf|png|jpe?g|webp|avif|gif|heic|heif|bmp)$/i,'').trim();
  return !stem || /^(?:screen ?shot|屏幕快照|螢幕快照)\s+[\d.-]+\s+(?:at\s+|上午|下午)?[\d.:]+(?:\s*[ap]m)?$/i.test(stem) || /^(?:img|image|photo|dscn?|pxl|scan|scanned document|document|file|pdf|screenshot|screen ?shot|untitled|照片|图片|截图|屏幕截图|截屏|扫描件|圖片|截圖|螢幕截圖|掃描件|未命名|文档|文件)[\s_()（）.\d:-]*$/i.test(stem) ||
    /^\d[\d_. -]{4,}$/.test(stem) || /^[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}$/i.test(stem);
}
