import {tr} from '../locales/i18n';
import type {PDFDocumentProxy} from 'pdfjs-dist/types/src/display/api';

export const uploadLimit=5*1024*1024;
export const largeRequest=()=>Error(tr('本次资料超过上传容量，请指定文件或页码后重试'));
export const unavailable=()=>Error(tr('没有找到对应的画板资料或页码'));

// Reduce the initial preview resolution for a large explicit comparison. The
// exact serialized size is checked separately, including names and history.
export function previewEdge(count:number){
  return Math.min(1200,Math.max(480,Math.floor(Math.sqrt(uploadLimit/count))));
}

function ordinal(token:string){
  if(/^\d+$/.test(token))return Number(token);
  const units:Record<string,number>={十:10,百:100,千:1000};
  let value=0,digits=0;
  for(const ch of token.replace(/[两兩]/g,'二').replace(/〇/g,'零')){
    if(units[ch]){value+=(digits || 1)*units[ch];digits=0;}
    else digits=digits*10+'零一二三四五六七八九'.indexOf(ch);
  }
  return value+digits;
}

const numeral=String.raw`\d{1,6}|[一二两兩三四五六七八九十百千零〇]{1,10}`;
const list=String.raw`(?:${numeral})(?:\s*(?:和|及|、|,|与|與|and|to|[页頁]?[-–~到至])\s*(?:第|#)?\s*(?:${numeral}))*`;
const pageList=new RegExp(String.raw`第\s*${list}\s*[页頁]|\b(?:pages?|pp?\.?|slides?)\s*#?\s*${list}(?!\d)`,'gi');

// Only explicit positive page references qualify. Preserve order so the
// model can associate the attached previews with the student's page list.
export function requestedPages(question:string){
  const text=question.normalize('NFKC');
  if(/不要|不看|别看|別看|不用|除外|跳过|跳過|exclude|except|do not|don['’]t|skip/i.test(text))return [];
  const pages=new Set<number>();
  for(const [match] of text.matchAll(pageList)){
    let previous=0,end=0;
    for(const part of match.matchAll(new RegExp(numeral,'g'))){
      const page=ordinal(part[0]);
      if(page<1 || page>100000)throw unavailable();
      if(previous && /[-–~到至]|to/i.test(match.slice(end,part.index))){
        const step=previous<page?1:-1;
        for(let n=previous;n!==page;n+=step)pages.add(n);
      }
      pages.add(page);previous=page;end=part.index+part[0].length;
    }
  }
  return [...pages];
}

export async function withPdf<T>(bytes:Uint8Array<ArrayBuffer>,signal:AbortSignal,run:(pdf:PDFDocumentProxy)=>Promise<T>){
  const {openPdf}=await import('../documents/pdf-import');
  signal.throwIfAborted();
  const task=openPdf(bytes);
  let stopping:Promise<void>|undefined;
  const cancel=()=>{stopping=task.destroy().catch(()=>{});};
  signal.addEventListener('abort',cancel,{once:true});
  try{return await run(await task.promise);}
  finally{signal.removeEventListener('abort',cancel);await (stopping??task.destroy());}
}
