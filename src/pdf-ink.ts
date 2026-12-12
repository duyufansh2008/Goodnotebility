import type {PageFrame} from './documents';
import {comparePaint,drawStroke,type Stroke,type BookAnchor} from './ink';
import {rotatePoint} from './rotation';

export function pdfAnchor(frame:PageFrame):BookAnchor{
  const {doc,rect,index,page}=frame;
  return {id:doc.id,page:index+1,...rotatePoint(doc,rect.x,rect.y),rotation:doc.rotation??0,scale:page.width/640};
}

export function pdfHit(frames:PageFrame[],point:{x:number;y:number}){
  const first=frames[0];
  if(!first)return;
  const {doc}=first;
  const p=rotatePoint(doc,point.x,point.y,-(doc.rotation??0));
  return frames.find(({rect:r})=>r.x<=p.x && p.x<=r.right && r.y<=p.y && p.y<=r.bottom);
}

export function pageMarks(strokes:Iterable<Stroke>){
  const groups=new Map<string,Stroke[]>();
  for(const s of strokes){
    if(!s.book)continue;
    const key=s.book.id+'-'+(s.book.page-1);
    const group=groups.get(key);
    if(group)group.push(s);else groups.set(key,[s]);
  }
  return groups;
}

// Each stroke retains the document transform from the time of writing. Replay
// it into a page-local layer, never applying a page eraser to the page image.
export function drawPageMarks(canvas:HTMLCanvasElement,frame:PageFrame,marks:Stroke[],quality=2){
  const {width,height}=frame.page;
  const k=Math.min(quality,3072/Math.max(width,height),Math.sqrt(4000000/(width*height)));
  canvas.width=Math.max(1,Math.round(width*k));canvas.height=Math.max(1,Math.round(height*k));
  const ctx=canvas.getContext('2d')!;
  for(const s of [...marks].sort(comparePaint)){
    const at=s.book!,scale=width/(640*at.scale);
    ctx.setTransform(canvas.width/width*scale,0,0,canvas.height/height*scale,0,0);
    ctx.rotate(-at.rotation);ctx.translate(-at.x,-at.y);
    drawStroke(ctx,s);
  }
}
