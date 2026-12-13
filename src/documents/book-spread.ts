import type {DocumentItem} from './documents';
import {drawStroke,comparePaint,type Stroke,type BookAnchor} from '../ink/ink';
import {rotatePoint,rotatedBounds} from '../canvas/rotation';

export const leafWidth=640,leafHeight=896;
export function spreadFrame(doc:DocumentItem){
  const {x,y,rotation=0}=doc;
  const cover=doc.pages[0];
  const scale=Math.max(cover.height/leafHeight,cover.width/leafWidth);
  const rect={x,y,right:x+leafWidth*2*scale,bottom:y+leafHeight*scale};
  return {x,y,rotation,scale,rect,box:rotatedBounds(doc,rect)};
}

export function pageAt(doc:DocumentItem,point:{x:number;y:number},first:number,count:number):BookAnchor|undefined{
  const {x,y,rotation,scale}=spreadFrame(doc);
  const local=rotatePoint(doc,point.x,point.y,-rotation);
  const dx=(local.x-x)/scale,dy=(local.y-y)/scale;
  if(dx<0 || dy<0 || dy>leafHeight || dx>leafWidth*2 || !count)return;
  const page=first+Number(dx>=leafWidth);
  if(page>count)return;
  return {id:doc.id,page,x,y,scale,rotation};
}

export function paintAnnotations(canvas:HTMLCanvasElement,items:Stroke[],ratio:number){
  const ctx=canvas.getContext('2d')!;
  const width=leafWidth*2*ratio,height=leafHeight*ratio;
  if(canvas.width!==width || canvas.height!==height){canvas.width=width;canvas.height=height;}
  else{ctx.resetTransform();ctx.clearRect(0,0,width,height);}
  for(const item of items.sort(comparePaint)){
    const anchor=item.book!;
    const k=ratio/anchor.scale;
    ctx.setTransform(k,0,0,k,0,0);
    ctx.rotate(-anchor.rotation);
    ctx.translate(-anchor.x,-anchor.y);
    drawStroke(ctx,item);
  }
}
