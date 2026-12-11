import {tr} from './i18n.ts';
import { limits, validateBackup, type Camera, type Item, type Tool } from './ink';
import { validColor } from './text';

export const ranges={...limits,text:[10,72]} as const;
export type BoardView={
  camera:Camera; tool:Tool|'text'; sizes:Record<Tool|'text',number>;
  colors:Record<'pencil'|'marker'|'text',string>; angle:number; selectedPdf:string;
};

export function readView(value:unknown):BoardView{
  const v=value as BoardView|null;
  const within=(n:number,min:number,max:number)=>Number.isFinite(n) && n>=min && n<=max;
  if(!v?.camera || !within(v.camera.x,-1e12,1e12) || !within(v.camera.y,-1e12,1e12) ||
     !within(v.camera.zoom,.125,8) || typeof v.tool!=='string' || !Object.hasOwn(ranges,v.tool) ||
     !within(v.angle,0,180) || !v.sizes || !v.colors ||
     !(Object.keys(ranges) as (keyof typeof ranges)[]).every(k=>within(v.sizes[k],ranges[k][0],ranges[k][1])) ||
     ![v.colors.pencil,v.colors.marker,v.colors.text].every(validColor) ||
     typeof v.selectedPdf!=='string' || !/^[\w-]{0,96}$/.test(v.selectedPdf))throw Error(tr("画板视图或工具设置无效"));
  return v;
}

export function checkFileSize(bytes:number){
  if(bytes>256*1024*1024)throw Error(tr("画板文件超过 256 MB，无法导出或导入"));
}

export function boardFile(strokes:Item[],view:BoardView):Blob{
  const lazyPdf=strokes.some(s=>s.tool==='document' && s.kind==='pdf' && s.pages.some(p=>!p.image));
  const version=lazyPdf?4:strokes.some(s=>s.tool==='document')?3:strokes.some(s=>s.tool==='text')?2:1;
  const payload={format:'miles-write',version,strokes,view:readView(view)};
  // Apply the reader's limits before offering a file as a recoverable backup.
  validateBackup(payload);
  const blob=new Blob([JSON.stringify(payload)],{type:'application/json'});
  checkFileSize(blob.size);
  return blob;
}
