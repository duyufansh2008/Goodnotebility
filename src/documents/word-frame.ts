import {language,tr} from '../locales/i18n.ts';
import { renderAsync } from 'docx-preview';
import html2canvas from 'html2canvas';
import JSZip from 'jszip';
import { officeExpandedLimit, pageLimit, previewLimit, type DocumentPage } from './documents';

async function receive(event:MessageEvent){
  if(event.source!==parent || event.origin!==location.origin || !event.ports[0])return;
  window.removeEventListener('message',receive);
  // All renderer code is loaded. Restrict the document and its layout clones to local image data.
  const policy=document.createElement('meta');
  policy.httpEquiv='Content-Security-Policy';
  policy.content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; frame-src about:; base-uri 'none'; form-action 'none'";
  document.head.append(policy);
  const port=event.ports[0];
  try{
    const {file,preview}=event.data instanceof File?{file:event.data,preview:false}:event.data as {file:File;preview:boolean};
    const zip=await JSZip.loadAsync(file);
    let total=0;
    for(const entry of Object.values(zip.files)){
      // JSZip exposes the central-directory size on the compressed entry before inflation.
      total+=(entry as unknown as {_data?:{uncompressedSize:number}})._data?.uncompressedSize ?? 0;
      if(total>officeExpandedLimit)throw Error(tr("Word 文档解压后过大，请转存为 PDF"));
    }
    if(!zip.file('word/document.xml'))throw Error(tr("无法识别 Word 文档"));
    const host=document.createElement('div');document.body.append(host);
    await renderAsync(file,host,undefined,{ignoreFonts:true,useBase64URL:true,inWrapper:false,renderAltChunks:false,renderComments:false,ignoreLastRenderedPageBreak:false});
    const sections=[...host.querySelectorAll<HTMLElement>('section.docx')];
    if(!sections.length)throw Error(tr("Word 文档没有可显示的页面"));
    await Promise.all([...host.querySelectorAll('img')].map(img=>img.decode().catch(()=>{})));
    const pages:DocumentPage[]=[];
    let totalBytes=0;
    sectionsLoop: for(const [i,section] of sections.entries()){
      port.postMessage({progress:tr("正在排版 Word · ")+(i+1)+' / '+sections.length});
      const rect=section.getBoundingClientRect(), width=Math.ceil(rect.width),height=Math.ceil(rect.height);
      if(width<1 || height<1 || width>8192 || height>180000)throw Error(tr("Word 排版超出范围，请转存为 PDF"));
      const nominal=parseFloat(getComputedStyle(section).minHeight) || width*1.414;
      // Word files can omit cached page breaks. Split long flowing sections into paper-sized slices.
      const slice=Math.max(1,Math.round(nominal));
      for(let y=0;y<height;y+=slice){
        if(preview && pages.length>=2)break sectionsLoop;
        if(pages.length>=pageLimit)throw Error(tr("文档超过 ")+pageLimit+tr(" 页"));
        const h=Math.min(height-y,slice);
        const c=await html2canvas(section,{x:0,y,width,height:h,scale:Math.min(1.75,2400/Math.max(width,h)),
          ignoreElements:el=>el.tagName==='LINK' || el.tagName==='SCRIPT',logging:false,backgroundColor:'#ffffff',useCORS:false,allowTaint:false});
        try{
          const image=c.toDataURL('image/jpeg',.94);
          if((totalBytes+=image.length)>previewLimit)throw Error(tr("Word 页面图像过大，请拆分后导入"));
          pages.push({width,height:h,image});
        }finally{c.width=c.height=1;}
      }
    }
    port.postMessage({pages});
  }catch(e){port.postMessage({error:(e as Error).message || tr("无法打开 Word 文档")});}
  finally{port.close();}
}
document.documentElement.lang=language;
document.title=tr('本地 Word 排版');
window.addEventListener('message',receive);
