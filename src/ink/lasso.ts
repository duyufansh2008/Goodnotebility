import type {Scene} from '../canvas/scene';
import {comparePaint,drawStroke,paintOrder,inkPoints, overlap, strokeBounds, union, type Box, type Item, type Stroke} from './ink.ts';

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

export function selectInk(scene:Scene,polygon:Position[]){
  if(polygon.length<3)return [];
  let region:Box|undefined;
  for(const {x,y} of polygon)region=union(region,{x,y,right:x,bottom:y});
  if(!region || region.right===region.x || region.bottom===region.y)return [];
  const ink=scene.inBox(region).filter((e):e is {stroke:Stroke;box:Box}=>isStroke(e.stroke) && e.stroke.tool!=='eraser');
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
  if(groups.size)for(const {stroke} of scene.entries.values())if(isStroke(stroke) && stroke.tool!=='eraser' && stroke.group && groups.has(stroke.group))ids.add(stroke.id);
  return [...ids];
}

export function prepareMove(scene:Scene,selected:Stroke[]){
  return preserveErasures(selected,[...scene.entries.values()].filter(e=>e.stroke.tool==='eraser'),box=>scene.inBox(box));
}

// Keep only consecutive eraser segments that can touch this stroke. A long
// sweep across the board must not be copied in full into every crossed line.
function maskSegments(stroke:Stroke,box:Box){
  const {points,size}=stroke,margin=size/2+1;
  const parts:NonNullable<Stroke['erasures']>=[];
  let start=-1;
  for(let i=0;i<points.length;i++){
    const a=points[Math.max(0,i-1)],b=points[i];
    const touches=Math.min(a.x,b.x)<=box.right+margin && Math.max(a.x,b.x)>=box.x-margin &&
      Math.min(a.y,b.y)<=box.bottom+margin && Math.max(a.y,b.y)>=box.y-margin;
    if(touches && start<0)start=Math.max(0,i-1);
    if(!touches && start>=0){parts.push({size,points:points.slice(start,i)});start=-1;}
  }
  if(start>=0)parts.push({size,points:points.slice(start)});
  return parts;
}

export function preserveErasures(selected:Stroke[],marks:{stroke:import('./ink').InkItem;box:Box}[],
  query=(box:Box)=>marks.filter(m=>overlap(m.box,box))){
  const last=marks.reduce((id,e)=>e.stroke.id.localeCompare(id)>0?e.stroke.id:id,'');
  return selected.map(s=>{
    const order=paintOrder(s);
    if(last.localeCompare(order)<=0)return s;
    const box=strokeBounds(s),erasures=[...s.erasures??[]];
    for(const {stroke} of query(box)){
      if(stroke.tool==='eraser' && stroke.id.localeCompare(order)>0)
        for(const part of maskSegments(stroke,box))erasures.push(part);
    }
    return {...s,afterEraser:last,erasures};
  });
}

function scaleLimits(strokes:Stroke[]){
  let min=0,max=Infinity;
  for(const s of strokes)for(const stroke of [s,...s.erasures??[]]){
    min=Math.max(min,.05/stroke.size);
    max=Math.min(max,1024/stroke.size);
  }
  return (scale:number)=>Math.max(min,Math.min(max,scale));
}

// The overlay is temporary. Transform the original vector samples only on commit.
export function previewInk(strokes:Stroke[],box:Box,canvas:HTMLCanvasElement){
  const layer=document.createElement('canvas');
  layer.setAttribute('aria-hidden','true');
  layer.style.cssText='position:absolute;inset:0;pointer-events:none;transform-origin:0 0';
  const width=box.right-box.x,height=box.bottom-box.y;
  const density=Math.min(devicePixelRatio*2,3072/Math.max(width,height));
  layer.width=Math.max(1,Math.ceil(width*density));
  layer.height=Math.max(1,Math.ceil(height*density));
  const ctx=layer.getContext('2d')!;
  ctx.setTransform(density,0,0,density,-box.x*density,-box.y*density);
  for(const stroke of [...strokes].sort(comparePaint))drawStroke(ctx,stroke);
  canvas.after(layer);
  const limit=scaleLimits(strokes);
  return {layer,move(change:InkTransform,camera:import('./ink').Camera){
    const k=limit(change.scale),x=box.x+change.x,y=box.y+change.y;
    layer.style.transform='translate('+((x-camera.x)*camera.zoom)+'px,'+((y-camera.y)*camera.zoom)+'px) scale('+(camera.zoom*k/density)+')';
    return {x,y,right:x+width*k,bottom:y+height*k};
  }};
}
export function transformInk(strokes:Stroke[],change:InkTransform):Stroke[]{
  const scale=scaleLimits(strokes)(change.scale);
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
  if(JSON.stringify(a.book)!==JSON.stringify(b.book))return false;
  if(a.tool!==b.tool || a.group!==b.group || a.size!==b.size || a.angle!==b.angle ||
    a.color!==b.color || a.customGray!==b.customGray || a.stabilizeZoom!==b.stabilizeZoom || a.points.length!==b.points.length)return false;
  if(a.afterEraser!==b.afterEraser || JSON.stringify(a.erasures)!==JSON.stringify(b.erasures))return false;
  if(JSON.stringify(a.shape)!==JSON.stringify(b.shape))return false;
  return a.points.every((p,i)=>{
    const q=b.points[i];
    return p.x===q.x && p.y===q.y && p.t===q.t && p.p===q.p && p.alt===q.alt && p.az===q.az && p.roll===q.roll;
  });
}
