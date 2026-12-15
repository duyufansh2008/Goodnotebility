import {validVoice,voicePrefix,type VoiceNote} from '../voice/recording.ts';
import {validRows,type Rows} from '../../shared/assistant-artifacts.ts';
import type { Box } from '../ink/ink';
import { rotatedBounds,rotatePoint } from '../canvas/rotation.ts';

export type DocumentPage = {
  width:number; height:number; image?:string;
  /** Unit image coordinates (bottom-left origin) to original PDF user space. */
  pdfMatrix?: [number,number,number,number,number,number];
};
export type BookNote={page:number;text:string};
export const videoTypes=['video/mp4','video/webm','video/quicktime','video/ogg'];
export type PdfMode='single'|'double'|'flip';
export type DocumentItem = {
  /** Native graph payload. Preserve it while editing placement on the web. */
  milesGraph?:string;
  milesPaper?:string;
  pdfMode?:PdfMode;
  id:string; tool:'document'; name:string; kind:'pdf'|'image'|'word'|'presentation'|'text'|'sheet'|'video'|'epub'|'recording'; voice?:VoiceNote; rows?:Rows;
  videoType?:string; notes?:BookNote[];
  x:number; y:number; pages:DocumentPage[]; original?:string; rotation?:number;
};
export type MediaItem=DocumentItem & ({kind:'image'|'video'|'epub'}|{kind:'pdf';pdfMode:'flip'});
export const isMedia=(doc:DocumentItem|undefined):doc is MediaItem=>doc?.kind==='image' || doc?.kind==='epub' || doc?.kind==='video' || doc?.kind==='pdf' && doc.pdfMode==='flip';
export type FileItem=DocumentItem & ({kind:Exclude<DocumentItem['kind'],'pdf'>}|{kind:'pdf';pdfMode:'flip'});
export const canTransformFile=(doc:DocumentItem):doc is FileItem=>doc.kind!=='pdf' || doc.pdfMode==='flip';
export type ImageItem=DocumentItem & {kind:'image'};
export const isImage=(doc:DocumentItem|undefined):doc is ImageItem=>doc?.kind==='image';
export const pdfPageLimit=1000, pageLimit=120, previewLimit=72*1024*1024;
export const localFileLimitMiB=128,localFileLimit=localFileLimitMiB*1024*1024;
export const officeExpandedLimit=192*1024*1024;
export const assistantAccept='.pdf,.docx,.ppt,.pptx,.txt,image/png,image/jpeg,image/webp,image/avif,image/gif,.heic,.heif,.bmp';
export const documentAccept=assistantAccept+',.epub,application/epub+zip,.mp4,.m4v,.mov,.webm,.ogv,'+videoTypes.join(',');
const pdfDataPrefix='data:application/pdf;base64,';
const pdfDataLimit=pdfDataPrefix.length+4*Math.ceil(localFileLimit/3);
export function pageFrames(item:DocumentItem) {
  const pair=item.pdfMode==='double' || item.pdfMode==='flip';
  let y=item.y;
  return item.pages.map((page,index)=>{
    const previous=pair && index%2?item.pages[index-1]:undefined;
    const x=item.x+(previous?previous.width+(item.pdfMode==='flip'?2:12):0);
    const rect:Box={x,y,right:x+page.width,bottom:y+page.height};
    if(!pair)y=rect.bottom+16;
    else if(previous && item.pdfMode==='double')y+=Math.max(page.height,previous.height)+16;
    return {page,rect,box:rotatedBounds(item,rect),doc:item,index};
  });
}
export type PageFrame=ReturnType<typeof pageFrames>[number];
export function pageHit(frames:PageFrame[],point:{x:number;y:number}){
  const first=frames[0];
  if(!first)return;
  const {doc}=first;
  const p=rotatePoint(doc,point.x,point.y,-(doc.rotation??0));
  return frames.find(({rect:r})=>r.x<=p.x && p.x<=r.right && r.y<=p.y && p.y<=r.bottom);
}

export function visibleFrames(doc:DocumentItem,index=0){
  const frames=pageFrames(doc);
  if(doc.pdfMode!=='flip')return frames;
  const start=2*Math.floor(Math.min(index,frames.length-1)/2);
  return frames.slice(start,start+2);
}
const inRange=(n:number,min:number,max:number)=>Number.isFinite(n) && n>=min && n<=max;
export function validDocument(d:DocumentItem,lazyPdf=true) {
  if(!['pdf','image','word','presentation','text','sheet','video','epub','recording'].includes(d.kind) || typeof d.name!=='string' || !d.name.length || d.name.length>255 ||
    !inRange(d.x,-1e10,1e10) || !inRange(d.y,-1e10,1e10) || !Array.isArray(d.pages) || !d.pages.length || d.pages.length>(d.kind==='pdf'?pdfPageLimit:pageLimit))return false;
  if(d.milesGraph!==undefined && (d.kind!=='image' || typeof d.milesGraph!=='string' ||
    d.milesGraph.length>1398104 || d.milesGraph.length%4!==0 || !/^[a-zA-Z0-9+/]+={0,2}$/.test(d.milesGraph)))return false;
  if(d.milesPaper!==undefined && (d.kind!=='image' || d.milesGraph!==undefined || typeof d.milesPaper!=='string' ||
    d.milesPaper.length>22369624 || d.milesPaper.length%4!==0 || !/^[a-zA-Z0-9+/]+={0,2}$/.test(d.milesPaper)))return false;
  if(d.kind==='recording'){
    if(!d.id.startsWith(voicePrefix) || !d.original || d.pages.length!==1 || !d.voice || !validVoice(d.voice))return false;
  }else if(d.voice!==undefined || d.id?.startsWith(voicePrefix))return false;
  if(d.pdfMode!==undefined && (d.kind!=='pdf' || !['single','double','flip'].includes(d.pdfMode)))return false;
  if((d.kind==='epub' || d.kind==='video') && (!d.original || d.pages.length!==1))return false;
  if(d.kind==='video' && !videoTypes.includes(d.videoType!))return false;
  if(d.notes!==undefined){
    if(d.kind!=='epub' || !Array.isArray(d.notes) || d.notes.length>10000)return false;
    const pages=new Set<number>();
    for(const note of d.notes){
      if(!note || !Number.isSafeInteger(note.page) || !inRange(note.page,0,99999) || pages.has(note.page) ||
        typeof note.text!=='string' || note.text.length>4000)return false;
      pages.add(note.page);
    }
  }
  if(d.rotation!==undefined && (!canTransformFile(d) || !inRange(d.rotation,-Math.PI,Math.PI)))return false;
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
