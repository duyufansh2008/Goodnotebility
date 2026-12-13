import {strokeBounds,union,comparePaint,drawStroke,type Box,type Stroke} from '../ink/ink';
import {preserveErasures} from '../ink/lasso';

export type Line={box:Box;strokes:Stroke[];last:number};
// Group only on the same page. Pen pauses help split adjacent columns.
// Timestamps may restart between sessions, so geometry is authoritative.
export function lines(strokes:Stroke[]){
  const groups=new Map<string,Stroke[]>(),out:Line[]=[];
  for(const s of strokes){
    if(s.shape || !s.points.length)continue;
    const key=s.book?JSON.stringify([s.book.id,s.book.page]):'';
    const list=groups.get(key)??[];
    if(s.book){
      const {rotation:r,scale,x,y}=s.book;
      // Normalize annotations to a 640-unit page, including marks made before a move.
      const transform=(p:Stroke['points'][number])=>({...p,
        x:((p.x-x)*Math.cos(r)+(p.y-y)*Math.sin(r))/scale,
        y:((p.y-y)*Math.cos(r)-(p.x-x)*Math.sin(r))/scale});
      list.push({...s,size:s.size/scale,points:s.points.map(transform),
        erasures:s.erasures?.map(e=>({size:e.size/scale,points:e.points.map(transform)}))});
    }else list.push(s);
    groups.set(key,list);
  }
  for(const list of groups.values()){
    const erasers=list.filter(s=>s.tool==='eraser').map(stroke=>({stroke,box:strokeBounds(stroke)}));
    const marks=preserveErasures(list.filter(s=>s.tool!=='eraser'),erasers);
    const runs:Line[]=[];
    for(const stroke of marks.sort(comparePaint)){
      const b=strokeBounds(stroke),t=stroke.points[0].t;
      let best:Line|undefined,cost=Infinity;
      for(let i=runs.length-1;i>=0;i--){
        const run=runs[i],a=run.box,h=Math.max(a.bottom-a.y,b.bottom-b.y);
        const gap=Math.max(0,b.x-a.right,a.x-b.right);
        const dy=Math.abs(b.y+b.bottom-a.y-a.bottom)/2;
        const recent=Math.abs(t-run.last)<1300;
        if(dy>h*.53 || gap>h*(recent?1.1:.52))continue;
        const merged=union(a,b);
        if(merged.right-merged.x>h*18)continue;
        const score=(dy+gap)/h+(recent?0:.12);
        if(score<cost){cost=score;best=run;}
        if(score<.1)break;
      }
      const last=stroke.points.at(-1)!.t;
      if(best){best.box=union(best.box,b);best.strokes.push(stroke);best.last=last;}
      else runs.push({box:b,strokes:[stroke],last});
    }
    out.push(...runs.sort((a,b)=>a.box.y-b.box.y || a.box.x-b.box.x));
  }
  return out;
}

export function renderLine({box,strokes}:Line){
  const scale=Math.min(96/(box.bottom-box.y),1920/(box.right-box.x));
  const canvas=new OffscreenCanvas(Math.ceil((box.right-box.x)*scale)+4,Math.ceil((box.bottom-box.y)*scale)+4);
  const ctx=canvas.getContext('2d',{willReadFrequently:true})!;
  ctx.setTransform(scale,0,0,scale,2-box.x*scale,2-box.y*scale);
  for(const stroke of strokes)drawStroke(ctx,{...stroke,color:'#000000'});
  ctx.resetTransform();
  const pixels=ctx.getImageData(0,0,canvas.width,canvas.height).data;
  let x=canvas.width,y=canvas.height,right=0,bottom=0;
  for(let i=3;i<pixels.length;i+=4)if(pixels[i]>25){
    const col=(i>>2)%canvas.width,row=Math.floor((i>>2)/canvas.width);
    x=Math.min(col,x);right=Math.max(col+1,right);y=Math.min(row,y);bottom=Math.max(row+1,bottom);
  }
  if(right<=x || bottom<=y)return;
  const padding=Math.max(2,(bottom-y)*.07);
  return {canvas,crop:{x:x-padding,y:y-padding,right:right+padding,bottom:bottom+padding}};
}
