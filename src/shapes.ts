type XY = {x:number; y:number};
export type Shape = { kind:'line'|'circle'|'square'|'rectangle'; x:number; y:number; rx:number; ry:number; angle:number };
const distance=(a:XY,b:XY)=>Math.hypot(a.x-b.x,a.y-b.y);
function line(a:XY,b:XY):Shape {
  return {kind:'line',x:(a.x+b.x)/2,y:(a.y+b.y)/2,rx:distance(a,b)/2,ry:0,angle:Math.atan2(b.y-a.y,b.x-a.x)};
}

// Equal arc-length samples keep a slow corner or a stationary Pencil from outweighing an edge.
export function fitShape(points:XY[],zoom:number):Shape|undefined {
  if(points.length<2)return;
  let length=0;
  for(let i=1;i<points.length;i++)length+=distance(points[i-1],points[i]);
  if(length*zoom<24)return;
  const first=points[0],last=points.at(-1)!, samples:XY[]=[first];
  let traveled=0;
  for(let i=1;i<points.length;i++){
    const a=points[i-1],b=points[i],d=distance(a,b);
    while(d>0 && samples.length<64 && samples.length*length/64<=traveled+d){
      const t=(samples.length*length/64-traveled)/d;
      samples.push({x:a.x+(b.x-a.x)*t,y:a.y+(b.y-a.y)*t});
    }
    traveled+=d;
  }
  samples.push(last);
  const chord=distance(first,last);
  if(chord>length*0.89){
    const deviation=Math.max(...samples.map(p=>Math.abs((p.x-first.x)*(last.y-first.y)-(p.y-first.y)*(last.x-first.x))/chord));
    if(deviation<=Math.max(2.8/zoom,chord*0.075))return line(first,last);
    return;
  }
  if(chord>length*.095 || points.length<5)return;
  const xs=samples.map(p=>p.x),ys=samples.map(p=>p.y);
  const cx=(Math.min(...xs)+Math.max(...xs))/2,cy=(Math.min(...ys)+Math.max(...ys))/2;
  const local=samples.map(p=>({x:p.x-cx,y:p.y-cy}));
  const radii=local.map(p=>Math.hypot(p.x,p.y));
  const radius=radii.reduce((a,b)=>a+b,0)/radii.length;
  if(radius*zoom<9)return;
  const perimeter=length+chord;
  let twiceArea=0;
  for(let i=0;i<local.length;i++){
    const a=local[i],b=local[(i+1)%local.length];
    twiceArea+=a.x*b.y-b.x*a.y;
  }
  const area=Math.abs(twiceArea)/2;
  const circleError=Math.sqrt(radii.reduce((sum,r)=>sum+(r/radius-1)**2,0)/radii.length);
  // Fit all orientations. Score distance to the four edges and require an actual loop around the box.
  let box:Shape|undefined,best=Infinity;
  for(let degrees=0;degrees<90;degrees+=2){
    const angle=degrees*Math.PI/180,c=Math.cos(angle),s=Math.sin(angle);
    const u=local.map(p=>p.x*c+p.y*s),v=local.map(p=>p.y*c-p.x*s);
    const left=Math.min(...u),right=Math.max(...u),top=Math.min(...v),bottom=Math.max(...v);
    const w=right-left,h=bottom-top,short=Math.min(w,h);
    if(short*zoom<14 || area<w*h*.78 || Math.abs(perimeter/(2*(w+h))-1)>.18)continue;
    let sum=0,worst=0;
    for(let i=0;i<u.length;i++){
      const error=Math.min(u[i]-left,right-u[i],v[i]-top,bottom-v[i])/short;
      sum+=error*error;worst=Math.max(worst,error);
    }
    const error=Math.sqrt(sum/u.length);
    if(worst>.14 || error>=best || error>.052)continue;
    best=error;
    const square=Math.abs(w-h)/Math.max(w,h)<.12;
    box={kind:square?'square':'rectangle',x:cx+(left+right)*c/2-(top+bottom)*s/2,
      y:cy+(left+right)*s/2+(top+bottom)*c/2,angle,rx:square?(w+h)/4:w/2,ry:square?(w+h)/4:h/2};
  }
  if(box && best*2<circleError)return box;
  if(circleError<.083 && Math.max(...radii.map(r=>Math.abs(r/radius-1)))<.22 &&
      Math.abs(perimeter/(2*Math.PI*radius)-1)<.15 && area>2.65*radius*radius)
    return {kind:'circle',x:cx,y:cy,rx:radius,ry:radius,angle:0};
  return box;
}

export function adjustShape(base:Shape, held:XY, tip:XY):Shape {
  if(base.kind==='line')return line({x:base.x-base.rx*Math.cos(base.angle),y:base.y-base.rx*Math.sin(base.angle)},tip);
  const a={x:held.x-base.x,y:held.y-base.y},b={x:tip.x-base.x,y:tip.y-base.y};
  const scale=Math.max(.05,Math.min(32,Math.hypot(b.x,b.y)/Math.max(.001,Math.hypot(a.x,a.y))));
  return {...base,rx:base.rx*scale,ry:base.ry*scale,angle:base.angle+Math.atan2(b.y,b.x)-Math.atan2(a.y,a.x)};
}
export function validShape(shape:Shape|null):boolean {
  if(!shape || !Number.isFinite(shape.x) || !Number.isFinite(shape.y) || Math.abs(shape.x)>1e10 || Math.abs(shape.y)>1e10 ||
      !Number.isFinite(shape.angle) || !Number.isFinite(shape.rx) || shape.rx<0 || shape.rx>2e10 ||
      !Number.isFinite(shape.ry) || shape.ry<0 || shape.ry>2e10)return false;
  return shape.kind==='line' ? shape.ry===0 : shape.kind==='rectangle' || ((shape.kind==='circle' || shape.kind==='square') && shape.rx===shape.ry);
}
export function shapeBox(s:Shape,pad:number) {
  const c=Math.abs(Math.cos(s.angle)),sn=Math.abs(Math.sin(s.angle));
  const w=(s.kind==='circle'?s.rx:s.rx*c+s.ry*sn)+pad, h=(s.kind==='circle'?s.ry:s.rx*sn+s.ry*c)+pad;
  return {x:s.x-w,right:s.x+w,y:s.y-h,bottom:s.y+h};
}
export function shapePath(s:Shape) {
  const path=new Path2D();
  if(s.kind==='circle'){path.arc(s.x,s.y,s.rx,0,2*Math.PI);path.closePath();return path;}
  const c=Math.cos(s.angle),sn=Math.sin(s.angle);
  const vertex=(u:number,v:number)=>[s.x+u*c-v*sn,s.y+u*sn+v*c] as const;
  path.moveTo(...vertex(-s.rx,-s.ry));path.lineTo(...vertex(s.rx,-s.ry));
  if(s.kind!=='line'){path.lineTo(...vertex(s.rx,s.ry));path.lineTo(...vertex(-s.rx,s.ry));path.closePath();}
  return path;
}
