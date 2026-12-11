import {validRows,type Rows} from './assistant-artifacts.ts';
import type { Box } from './ink';
import { rotatedBounds } from './rotation.ts';

export type DocumentPage = {
  width:number; height:number; image?:string;
  /** Unit image coordinates (bottom-left origin) to original PDF user space. */
  pdfMatrix?: [number,number,number,number,number,number];
};
export type DocumentItem = {
  id:string; tool:'document'; name:string; kind:'pdf'|'image'|'word'|'presentation'|'text'|'sheet'; rows?:Rows;
  x:number; y:number; pages:DocumentPage[]; original?:string; rotation?:number;
};
export type ImageItem=DocumentItem & {kind:'image'};
export const isImage=(doc:DocumentItem|undefined):doc is ImageItem=>doc?.kind==='image';
export const pageLimit=120, previewLimit=72*1024*1024;
export const localFileLimitMiB=128,localFileLimit=localFileLimitMiB*1024*1024;
export const officeExpandedLimit=192*1024*1024;
export const documentAccept='.pdf,.docx,.ppt,.pptx,.txt,image/png,image/jpeg,image/webp,image/avif,image/gif,.heic,.heif,.bmp';
const pdfDataPrefix='data:application/pdf;base64,';
const pdfDataLimit=pdfDataPrefix.length+4*Math.ceil(localFileLimit/3);
export function pageFrames(item:DocumentItem) {
  let y=item.y;
  return item.pages.map((page,index)=>{
    const rect:Box={x:item.x,y,right:item.x+page.width,bottom:y+page.height};
    y=rect.bottom+16;
    return {page,rect,box:rotatedBounds(item,rect),doc:item,index};
  });
}
const inRange=(n:number,min:number,max:number)=>Number.isFinite(n) && n>=min && n<=max;
export function validDocument(d:DocumentItem,lazyPdf=true) {
  if(!['pdf','image','word','presentation','text','sheet'].includes(d.kind) || typeof d.name!=='string' || !d.name.length || d.name.length>255 ||
    !inRange(d.x,-1e10,1e10) || !inRange(d.y,-1e10,1e10) || !Array.isArray(d.pages) || !d.pages.length || d.pages.length>pageLimit)return false;
  if(d.rotation!==undefined && (d.kind!=='image' || !inRange(d.rotation,-Math.PI,Math.PI)))return false;
  if(d.kind==='sheet' && !validRows(d.rows))return false;
  if(d.kind!=='pdf' && d.original!==undefined && !(typeof d.original==='string' && d.original.length<=pdfDataLimit+100 &&
    /^data:application\/octet-stream;base64,[A-Za-z0-9+/]+=*$/.test(d.original)))return false;
  if(d.kind==='pdf' && !(typeof d.original==='string' && d.original.length<=pdfDataLimit && /^data:application\/pdf;base64,[A-Za-z0-9+/]+=*$/.test(d.original)))return false;
  let length=0;
  return d.pages.every(p=>p && inRange(p.width,0.01,32768) && inRange(p.height,0.01,32768) &&
    ((lazyPdf && d.kind==='pdf' && p.image===undefined) || (typeof p.image==='string' && (length+=p.image.length)<=previewLimit &&
      /^data:image\/(?:jpeg|png);base64,[A-Za-z0-9+/]+=*$/.test(p.image))) &&
    (d.kind!=='pdf' || (Array.isArray(p.pdfMatrix) && p.pdfMatrix.length===6 && p.pdfMatrix.every(v=>inRange(v,-1e10,1e10)))));
}
export function download(blob:Blob,name:string) {
  const url=URL.createObjectURL(blob), link=document.createElement('a');
  link.href=url;link.download=name;link.click();
  setTimeout(()=>URL.revokeObjectURL(url),60000);
}
