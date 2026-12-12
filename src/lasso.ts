import {paintOrder,inkPoints, overlap, strokeBounds, union, type Box, type Item, type Stroke} from './ink';

export type Position = {x:number;y:number};
export type InkTransform = {x:number;y:number;scale:number;anchor:Position};

export function isStroke(item:Item|undefined):item is Stroke {
  return !!item && item.tool!=='text' && item.tool!=='document';
}

export function lassoBounds(strokes:Stroke[]):Box|undefined {
  let box:Box|undefined;
  for(const stroke of strokes)box=union(box,strokeBounds(stroke));
  return box;
}

function inside(polygon:Position[],point:Position){
  let hit=false;
  for(let i=0,j=polygon.length-1;i<polygon.length;j=i++){
    const a=polygon[i],b=polygon[j];
    if((a.y>point.y)!==(b.y>point.y) && point.x<(b.x-a.x)*(point.y-a.y)/(b.y-a.y)+a.x)hit=!hit;
  }
  return hit;
}

function crossing(a:Position,b:Position,c:Position,d:Position){
  const dx=b.x-a.x,dy=b.y-a.y,ex=d.x-c.x,ey=d.y-c.y;
  const span=dx*ey-dy*ex;
  if(!span)return false;
  const t=((c.x-a.x)*ey-(c.y-a.y)*ex)/span;
  const u=((c.x-a.x)*dy-(c.y-a.y)*dx)/span;
  return t>=0 && t<=1 && u>=0 && u<=1;
}

function outline(stroke:Stroke):Position[]{
  const shape=stroke.shape;
  if(!shape)return stroke.points;
  const {x,y,rx,ry,angle,kind}=shape;
  const c=Math.cos(angle),s=Math.sin(angle);
  const at=(a:number,b:number)=>({x:x+a*c-b*s,y:y+a*s+b*c});
  if(kind==='line')return [at(-rx,0),at(rx,0)];
  if(kind==='circle')return Array.from({length:49},(_,i)=>at(rx*Math.cos(i*Math.PI/24),ry*Math.sin(i*Math.PI/24)));
  return [at(-rx,-ry),at(rx,-ry),at(rx,ry),at(-rx,ry),at(-rx,-ry)];
}

export function selectInk(entries:Iterable<{stroke:Item;box:Box}>,polygon:Position[]){
  if(polygon.length<3)return [];
  let region:Box|undefined;
  for(const {x,y} of polygon)region=union(region,{x,y,right:x,bottom:y});
  if(!region || region.right===region.x || region.bottom===region.y)return [];
  const ink=[...entries].filter((e):e is {stroke:Stroke;box:Box}=>isStroke(e.stroke) && e.stroke.tool!=='eraser');
  const groups=new Set<string>(),ids=new Set<string>();
  for(const {stroke,box} of ink){
    if(!overlap(box,region))continue;
    const path=outline(stroke);
    const hit=path.some((p,i)=>inside(polygon,p) || (i>0 &&
      polygon.some((q,j)=>crossing(path[i-1],p,q,polygon[(j+1)%polygon.length]))));
    if(!hit)continue;
    ids.add(stroke.id);
    if(stroke.group)groups.add(stroke.group);
  }
  for(const {stroke} of ink)if(stroke.group && groups.has(stroke.group))ids.add(stroke.id);
  return [...ids];
}

export function prepareMove(entries:Iterable<{stroke:Item;box:Box}>,selected:Stroke[]){
  const marks=[...entries].filter((e):e is {stroke:Stroke;box:Box}=>e.stroke.tool==='eraser');
  const last=marks.reduce((id,e)=>e.stroke.id.localeCompare(id)>0?e.stroke.id:id,'');
  return selected.map(s=>{
    const order=paintOrder(s);
    if(last.localeCompare(order)<=0)return s;
    const box=strokeBounds(s),erasures=[...s.erasures??[]];
    for(const {stroke,box:area} of marks){
      if(stroke.id.localeCompare(order)>0 && overlap(area,box))
        erasures.push({size:stroke.size,points:stroke.points});
    }
    return {...s,afterEraser:last,erasures};
  });
}

export function transformInk(strokes:Stroke[],change:InkTransform):Stroke[]{
  let min=0,max=Infinity;
  for(const s of strokes)for(const stroke of [s,...s.erasures??[]]){
    min=Math.max(min,.05/stroke.size);
    max=Math.min(max,1024/stroke.size);
  }
  const scale=Math.max(min,Math.min(max,change.scale));
  const {anchor}=change;
  const move=(p:Position)=>({x:anchor.x+(p.x-anchor.x)*scale+change.x,y:anchor.y+(p.y-anchor.y)*scale+change.y});
  return strokes.map(stroke=>({
    ...stroke,size:stroke.size*scale,
    ...(stroke.erasures && {erasures:stroke.erasures.map(mask=>({
      size:mask.size*scale,points:mask.points.map(p=>({...p,...move(p)}))
    }))}),
    points:(scale===1?stroke.points:[...inkPoints(stroke)]).map(p=>({...p,...move(p)})),
    ...(scale!==1 && {stabilizeZoom:undefined}),
    ...(stroke.shape && {shape:{...stroke.shape,...move(stroke.shape),rx:stroke.shape.rx*scale,ry:stroke.shape.ry*scale}}),
  }));
}

export function sameStroke(a:Stroke,b:Stroke){
  if(a===b)return true;
  if(a.tool!==b.tool || a.group!==b.group || a.size!==b.size || a.angle!==b.angle ||
    a.color!==b.color || a.stabilizeZoom!==b.stabilizeZoom || a.points.length!==b.points.length)return false;
  if(a.afterEraser!==b.afterEraser || JSON.stringify(a.erasures)!==JSON.stringify(b.erasures))return false;
  if(JSON.stringify(a.shape)!==JSON.stringify(b.shape))return false;
  return a.points.every((p,i)=>{
    const q=b.points[i];
    return p.x===q.x && p.y===q.y && p.t===q.t && p.p===q.p && p.alt===q.alt && p.az===q.az && p.roll===q.roll;
  });
}
