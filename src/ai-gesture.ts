import { pigment,type Point,type Stroke } from './ink';

export type Anchor={x:number;y:number};
export type InkCue=Anchor & {trace:string;size:number;color:string};

// A small winding stroke or a compact back-and-forth tangle. Measure in screen pixels at any zoom.
export function inkKnot(stroke:Stroke,zoom:number) {
  const p=stroke.points;
  if(stroke.tool==='eraser' || p.length<8 || p.length>6000 || (stroke.shape && stroke.shape.kind!=='circle'))return;
  let left=p[0].x,right=left,top=p[0].y,bottom=top,length=0;
  for(let i=1;i<p.length;i++){
    const {x,y}=p[i];left=Math.min(left,x);right=Math.max(right,x);top=Math.min(top,y);bottom=Math.max(bottom,y);
    length+=Math.hypot(x-p[i-1].x,y-p[i-1].y);
  }
  const w=right-left,h=bottom-top,d=Math.max(w,h);
  if(d*zoom<7 || d*zoom>76 || Math.min(w,h)<d*.42 || length<d*2.55)return;
  const x=(left+right)/2,y=(top+bottom)/2;
  let turn=0;
  for(let i=1;i<p.length;i++){
    const a=p[i-1],b=p[i];
    turn+=Math.atan2((a.x-x)*(b.y-y)-(a.y-y)*(b.x-x),(a.x-x)*(b.x-x)+(a.y-y)*(b.y-y));
  }
  if(Math.abs(turn)<Math.PI*1.65 && length<d*4.4)return;
  return {x,y,radius:d/2};
}

export function cueAt(stroke:Stroke,knot:{x:number;y:number;radius:number},camera:{x:number;y:number;zoom:number}):InkCue {
  const {x,y,zoom}=camera;
  const size=knot.radius*zoom*2+8;
  return {x:(knot.x-x)*zoom,y:(knot.y-y)*zoom,size,color:pigment(stroke),
    trace:stroke.points.filter((_,i)=>i%Math.max(1,Math.ceil(stroke.points.length/140))===0)
      .map(p=>[(p.x-knot.x)*zoom+size/2,(p.y-knot.y)*zoom+size/2].map(n=>n.toFixed(1)).join(',')).join(' ')};
}
