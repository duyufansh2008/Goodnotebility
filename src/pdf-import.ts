import { getDocument, GlobalWorkerOptions } from 'pdfjs-dist/legacy/build/pdf.mjs';
import worker from 'pdfjs-dist/legacy/build/pdf.worker.min.mjs?url';
import { bitmap } from './local-media';
import { pageLimit, previewLimit, type DocumentPage } from './documents';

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
export async function pdfPages(file:File, progress:(value:string)=>void,preview=false) {
  const task=getDocument({data:new Uint8Array(await file.arrayBuffer()),isEvalSupported:false,useWasm:false,
    enableXfa:false,enableHWA:false,stopAtErrors:true,useWorkerFetch:false,
    CMapReaderFactory:CharacterMaps,StandardFontDataFactory:StandardFonts,wasmUrl:assets+'wasm/'});
  const pages:DocumentPage[]=[];
  let bytes=0;
  try {
    const pdf=await task.promise;
    if(!preview && pdf.numPages>pageLimit)throw Error('PDF 超过 '+pageLimit+' 页，请拆分后导入');
    for(let i=1;i<=(preview?Math.min(2,pdf.numPages):pdf.numPages);i++){
      progress('正在打开 PDF · '+i+' / '+pdf.numPages);
      const page=await pdf.getPage(i),view=page.getViewport({scale:1}),{width,height}=view;
      if(Math.min(width,height)<.01 || Math.max(width,height)>32768)throw Error('PDF 页面尺寸超出范围');
      const canvas=bitmap(width,height);
      try {
        await page.render({canvas,viewport:view,transform:[canvas.width/width,0,0,canvas.height/height,0,0],background:'white'}).promise;
        const [x,y]=view.convertToPdfPoint(0,height);
        const [r,s]=view.convertToPdfPoint(width,height),[t,u]=view.convertToPdfPoint(0,0);
        const image=canvas.toDataURL('image/jpeg',.94);
        if((bytes+=image.length)>previewLimit)throw Error('PDF 图像过大，请拆分后导入');
        pages.push({width,height,image,pdfMatrix:[r-x,s-y,t-x,u-y,x,y]});
      } finally {canvas.width=canvas.height=1;page.cleanup();}
    }
    return pages;
  } catch(e) {
    if((e as Error).name==='PasswordException')throw Error('请先在本机解锁 PDF，再导入');
    throw e;
  } finally {await task.destroy();}
}
