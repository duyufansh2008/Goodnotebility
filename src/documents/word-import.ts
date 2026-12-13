import {tr} from '../locales/i18n.ts';
import type { DocumentPage } from './documents';

// This renderer receives one local file over a private port. Even linked Word images cannot access the network.
export async function wordPages(file:File,progress:(value:string)=>void,preview=false):Promise<DocumentPage[]> {
  const frame=document.createElement('iframe');
  frame.setAttribute('aria-hidden','true');frame.tabIndex=-1;
  frame.className='word-frame';frame.src='./word.html';
  const ports=new MessageChannel();
  try{
    return await new Promise<DocumentPage[]>((resolve,reject)=>{
      const timeout=setTimeout(()=>reject(Error(tr("Word 排版超时，请转存为 PDF"))),120000);
      ports.port1.onmessage=({data})=>{
        if(data.progress){progress(data.progress);return;}
        clearTimeout(timeout);
        if(data.error)reject(Error(data.error));else resolve(data.pages);
      };
      frame.onload=()=>{
        frame.onload=null;
        frame.contentWindow!.postMessage(preview?{file,preview}:file,location.origin,[ports.port2]);
      };
      document.body.append(frame);
    });
  }finally{ports.port1.close();frame.remove();}
}
