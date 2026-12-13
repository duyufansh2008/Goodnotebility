import {canTransformFile,visibleFrames,type FileItem} from '../documents/documents';
import {union,type Box,type Item} from '../ink/ink';
import {spreadFrame} from '../documents/book-spread';
import {isSheet,sheetLayout} from '../text/sheet';
import {layoutText,type TextItem} from '../text/text';
import {rotatePoint,rotatedBounds} from './rotation';

export type Block=TextItem|FileItem;
export const editableBlock=(item:Item|undefined):item is Block=>item?.tool==='text' || (item?.tool==='document' && canTransformFile(item));
export const contains=(box:Box,x:number,y:number,pad=0)=>x>=box.x-pad && x<=box.right+pad && y>=box.y-pad && y<=box.bottom+pad;
export function blockRect(block:Block,page?:number):Box{
  if(block.tool==='text')return layoutText(block).box;
  if(block.kind==='epub' && page!==undefined)return spreadFrame(block).rect;
  return visibleFrames(block,page).reduce<Box|undefined>((box,frame)=>union(box,frame.rect),undefined)!;
}
export function blockBox(block:Block):Box{
  return rotatedBounds(block,blockRect(block));
}
export function containsBlock(block:Block,x:number,y:number,pad=0){
  const point=rotatePoint(block,x,y,-(block.rotation??0));
  return contains(blockRect(block),point.x,point.y,pad);
}
export function blockCenter(block:Block,page?:number){
  const b=blockRect(block,page);
  return rotatePoint(block,(b.x+b.right)/2,(b.y+b.bottom)/2);
}
export function moveBlock(block:Block,dx:number,dy:number):Block{
  return dx || dy?{...block,x:block.x+dx,y:block.y+dy}:block;
}
export function rotateBlock(block:Block,angle:number,page?:number):Block{
  const rotation=Math.atan2(Math.sin(angle),Math.cos(angle));
  if(Math.abs(rotation-(block.rotation??0))<1e-8)return block;
  const center=blockCenter(block,page);
  const rotated={...block,rotation};
  const next=blockCenter(rotated,page);
  return moveBlock(rotated,center.x-next.x,center.y-next.y);
}
export function resizeBlock(block:Block,factor:number):Block{
  if(!Number.isFinite(factor))return block;
  if(block.tool==='text'){
    const k=Math.max(8/block.size,32/block.width,Math.min(factor,96/block.size,4096/block.width));
    return k===1?block:{...block,size:block.size*k,width:block.width*k};
  }
  const sides=block.pages.flatMap(p=>[p.width,p.height]);
  const largest=Math.max(...sides),smallest=Math.min(...sides);
  const scale=isSheet(block)?block.pages[0].width/sheetLayout(block.rows).width:undefined;
  const min=scale===undefined?Math.max(.01/smallest,12/largest):.25/scale;
  const max=scale===undefined?32768/largest:Math.min(4/scale,32768/largest);
  const k=Math.max(Math.min(1,min),Math.min(factor,max));
  return k===1?block:{...block,pages:block.pages.map(p=>({...p,width:p.width*k,height:p.height*k}))};
}

type Position={x:number;y:number};
export function mediaTransform(image:FileItem,a:Position,b:Position){
  const angle=Math.atan2(b.y-a.y,b.x-a.x);
  const distance=Math.max(.001,Math.hypot(b.x-a.x,b.y-a.y));
  return (first:Position,second:Position):FileItem=>{
    const dx=second.x-first.x,dy=second.y-first.y;
    const resized=resizeBlock(image,Math.hypot(dx,dy)/distance) as FileItem;
    const scale=resized.pages[0].width/image.pages[0].width;
    const delta=Math.atan2(dy,dx)-angle;
    const rotation=(image.rotation??0)+delta;
    // Fix the point between the fingers, including when size was clamped.
    const start={x:(a.x+b.x)/2,y:(a.y+b.y)/2};
    const point=rotatePoint(start,image.x,image.y,delta);
    return {...resized,rotation:Math.atan2(Math.sin(rotation),Math.cos(rotation)),
      x:(first.x+second.x)/2+(point.x-start.x)*scale,
      y:(first.y+second.y)/2+(point.y-start.y)*scale};
  };
}

export function sameBlock(a:Block,b:Block){
  if(a.id!==b.id || a.x!==b.x || a.y!==b.y || (a.rotation??0)!==(b.rotation??0))return false;
  if(a.tool==='text' && b.tool==='text')return a.text===b.text && a.size===b.size && a.width===b.width && a.color===b.color;
  return a.tool==='document' && b.tool==='document' && a.kind===b.kind && a.pdfMode===b.pdfMode && a.name===b.name &&
    a.pages.length===b.pages.length && a.pages.every((p,i)=>p.width===b.pages[i].width && p.height===b.pages[i].height && p.image===b.pages[i].image) &&
    JSON.stringify(a.rows)===JSON.stringify(b.rows) && JSON.stringify(a.notes)===JSON.stringify(b.notes) &&
    (a.voice===b.voice || JSON.stringify(a.voice)===JSON.stringify(b.voice));
}
