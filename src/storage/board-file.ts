import {tr} from '../locales/i18n.ts';
import { limits, oldGraphite, validateBackup, type Camera, type Item, type Tool } from '../ink/ink';
import { validColor } from '../../shared/board-text.ts';

export const ranges={...limits,text:[10,72]} as const;
export type BoardView={
  camera:Camera; tool:Tool|'text'; sizes:Record<Tool|'text',number>;
  customGray?:true; colors:Record<'pencil'|'marker'|'text',string>; angle:number; selectedPdf:string;
};

export function readView(value:unknown):BoardView{
  const v=value as BoardView|null;
  const within=(n:number,min:number,max:number)=>Number.isFinite(n) && n>=min && n<=max;
  if(!v?.camera || !within(v.camera.x,-1e12,1e12) || !within(v.camera.y,-1e12,1e12) ||
     !within(v.camera.zoom,.125,8) || typeof v.tool!=='string' || !Object.hasOwn(ranges,v.tool) ||
     !within(v.angle,0,180) || !v.sizes || !v.colors ||
     !(Object.keys(ranges) as (keyof typeof ranges)[]).every(k=>within(v.sizes[k],ranges[k][0],ranges[k][1])) ||
     ![v.colors.pencil,v.colors.marker,v.colors.text].every(validColor) ||
     (v.customGray!==undefined && (v.customGray!==true || v.colors.pencil!==oldGraphite)) ||
     typeof v.selectedPdf!=='string' || !/^[\w-]{0,96}$/.test(v.selectedPdf))throw Error(tr("画板视图或工具设置无效"));
  return v;
}

const MiB=1024*1024,legacyLimit=256*MiB,archiveLimit=2048*MiB;
const signature='MilesWrite/5\n';
const invalid=()=>Error(tr('文件格式不受支持'));

export function attachmentSize(items:Iterable<Item>){
  let bytes=0;
  for(const item of items)if(item.tool==='document'){
    bytes+=item.original?.length ?? 0;
    bytes+=item.milesGraph?.length ?? 0;
    bytes+=item.milesPaper?.length ?? 0;
    if(item.voice)bytes+=new Blob([JSON.stringify(item.voice)]).size;
    if(item.notes)bytes+=new Blob([JSON.stringify(item.notes)]).size;
    for(const page of item.pages)bytes+=page.image?.length ?? 0;
  }
  return bytes;
}
export function checkAttachments(bytes:number){
  if(bytes>=archiveLimit)throw Error(tr('附件总量已接近 2 GiB，请新建画板'));
  return bytes>=legacyLimit*.9;
}

// Each JSON array is independently bounded and validated. Joining their interiors
// as Blob slices keeps small exports byte-compatible with ordinary JSON readers.
export function boardFile(strokes:Item[],view:BoardView):Blob{
  readView(view);
  if(new Set(strokes.map(item=>item.id)).size!==strokes.length)throw invalid();
  const chunks:Blob[]=[];
  let batch:Item[]=[],weight=0,total=0,points=0;
  function flush(){
    if(!batch.length)return;
    validateBackup({format:'miles-write',version:4,strokes:batch});
    const part=new Blob([JSON.stringify(batch)]);
    total+=part.size;
    if(part.size>legacyLimit || total>archiveLimit)throw Error(tr('备份过大，请拆分画板'));
    chunks.push(part);batch=[];weight=0;
  }
  for(const item of strokes){
    const n=item.tool==='document'?0:item.tool==='text'?item.text.length:
      item.points.length+(item.erasures??[]).reduce((sum,e)=>sum+e.points.length,0);
    if(item.tool==='document' || weight+n>32000 || batch.length>=1024)flush();
    weight+=n;points+=n;batch.push(item);
    if(item.tool==='document')flush();
  }
  flush();
  if(strokes.length<=100000 && points<=1500000 && total+4096<=legacyLimit){
    const lazy=strokes.some(s=>s.tool==='document' && s.kind==='pdf' && s.pages.some(p=>!p.image));
    const version=lazy?4:strokes.some(s=>s.tool==='document')?3:strokes.some(s=>s.tool==='text')?2:1;
    const parts:BlobPart[]=['{"format":"miles-write","version":'+version+',"strokes":['];
    chunks.forEach((chunk,i)=>{if(i)parts.push(',');parts.push(chunk.slice(1,-1));});
    parts.push('],"view":',JSON.stringify(view),'}');
    const file=new Blob(parts,{type:'application/json'});
    if(file.size<=legacyLimit)return file;
  }
  const header=new Blob([JSON.stringify({view,sizes:chunks.map(chunk=>chunk.size)})]);
  const file=new Blob([signature,String(header.size).padStart(8,'0'),header,...chunks],{type:'application/octet-stream'});
  if(header.size>MiB || file.size>archiveLimit || chunks.length>100000 || strokes.length>500000)throw Error(tr('备份过大，请拆分画板'));
  return file;
}

export async function readBoardFile(file:Blob):Promise<{items:Item[];view?:BoardView}>{
  if(file.size>archiveLimit)throw Error(tr('备份超过 2 GiB'));
  const decoder=new TextDecoder('utf-8',{fatal:true});
  const text=async(start:number,end:number)=>decoder.decode(await file.slice(start,end).arrayBuffer());
  const prefix=await file.slice(0,signature.length+8).text();
  if(!prefix.startsWith(signature)){
    if(file.size>legacyLimit)throw Error(tr('画板文件超过 256 MB，无法导出或导入'));
    const data=JSON.parse(await file.text());
    return {items:validateBackup(data),view:data.view===undefined?undefined:readView(data.view)};
  }
  const length=Number(prefix.slice(signature.length));
  if(!Number.isSafeInteger(length) || length<1 || length>MiB)throw invalid();
  let offset=signature.length+8;
  const header=JSON.parse(await text(offset,offset+length));
  offset+=length;
  const view=readView(header.view),items:Item[]=[],ids=new Set<string>();
  if(!Array.isArray(header.sizes) || header.sizes.length>100000)throw invalid();
  for(const size of header.sizes){
    if(!Number.isSafeInteger(size) || size<3 || size>legacyLimit || offset+size>file.size)throw invalid();
    const strokes=JSON.parse(await text(offset,offset+size));
    offset+=size;
    for(const item of validateBackup({format:'miles-write',version:4,strokes})){
      if(ids.has(item.id) || items.length>=500000)throw invalid();
      ids.add(item.id);items.push(item);
    }
  }
  if(offset!==file.size)throw invalid();
  return {items,view};
}
