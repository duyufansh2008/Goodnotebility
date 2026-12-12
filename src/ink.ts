import {tr} from './i18n.ts';
import { raster, rasterContext, type RasterContext } from './render/raster.ts';
import { validDocument, type DocumentItem } from './documents.ts';
import { validColor } from './text.ts';
import type { TextItem } from './text.ts';
import { shapeBox, shapePath, validShape } from './shapes.ts';
import type { Shape } from './shapes.ts';
export type Tool = 'pencil' | 'eraser' | 'marker';
export type Point = { x: number; y: number; t: number; p: number; alt: number; az: number; roll: number };
type Erasure = {size:number;points:Point[]};
// Keep samples in world coordinates. The transform at pen-down lets ink follow
// the page without rewriting samples as the book moves or changes scale.
export type BookAnchor={id:string;page:number;x:number;y:number;scale:number;rotation:number};
export type Stroke = { book?:BookAnchor; afterEraser?:string; erasures?:Erasure[]; id: string; tool: Tool; size: number; angle: number; points: Point[]; group?: string; stabilizeZoom?: number; shape?: Shape; color?: string };
export type InkItem = Stroke | TextItem;
export type Item = InkItem | DocumentItem;
export type Box = { x: number; y: number; right: number; bottom: number };
export type Camera = { x: number; y: number; zoom: number };
export const limits = { pencil: [0.6, 18], eraser: [4, 80], marker: [3, 48] } as const;
let previousTime = 0;
export function newId() {
  previousTime = Math.max(previousTime + 1, Date.now());
  return previousTime.toString().padStart(15, '0') + '-' + crypto.randomUUID();
}
export function bounds(points: Point[], size: number): Box {
  let x = Infinity, y = Infinity, right = -Infinity, bottom = -Infinity;
  for (const p of points) {
    x = Math.min(x, p.x); y = Math.min(y, p.y);
    right = Math.max(right, p.x); bottom = Math.max(bottom, p.y);
  }
  const pad = size * 2 + 2;
  return { x: x-pad, y: y-pad, right: right+pad, bottom: bottom+pad };
}
export function strokeBounds(s:Stroke) {
  return s.shape ? shapeBox(s.shape,s.size*2+2) : bounds(s.points,s.size);
}
export function union(a: Box | undefined, b: Box): Box {
  if (!a) return b;
  return { x:Math.min(a.x,b.x), y:Math.min(a.y,b.y), right:Math.max(a.right,b.right), bottom:Math.max(a.bottom,b.bottom) };
}

// Only the transient tip is extrapolated. Brush pressure and pose stay at the last real sample.
export function predictedTip(points: Point[], future: Point[], frameMs: number, zoom: number): Point[] {
  if (!future.length || points.length<2) return [];
  const tip=points[points.length-1];
  const first=Math.max(0,points.length-9);
  const minTravel=0.5/zoom;
  let anchor=points.length-2;
  while(anchor>=first && Math.hypot(tip.x-points[anchor].x,tip.y-points[anchor].y)<minTravel) anchor--;
  if(anchor<first) return [];
  const prev=points[anchor], dx=tip.x-prev.x, dy=tip.y-prev.y;
  const distance=Math.hypot(dx,dy);
  let horizon=frameMs;
  for(let i=anchor-1;i>=first;i--){
    const ax=prev.x-points[i].x, ay=prev.y-points[i].y, before=Math.hypot(ax,ay);
    if(before<minTravel)continue;
    horizon*=Math.max(0,Math.min(1,(ax*dx+ay*dy)/(distance*before)));
    break;
  }
  const until=tip.t+horizon;
  let remaining=Math.min(24/zoom, distance*horizon/Math.max(1,tip.t-prev.t));
  let from=tip;
  const result:Point[]=[];
  for(const next of future){
    if(next.t<=from.t)continue;
    const vx=next.x-from.x, vy=next.y-from.y, length=Math.hypot(vx,vy);
    if(!length || vx*dx+vy*dy<=0)break;
    const f=Math.min(1,(until-from.t)/(next.t-from.t),remaining/length);
    if(f<=0)break;
    from={...tip,x:from.x+vx*f,y:from.y+vy*f,t:from.t+(next.t-from.t)*f};
    result.push(from);
    if(f<1 || from.t>=until)break;
    remaining-=length;
  }
  return result;
}
export function overlap(a: Box, b: Box) {
  return a.x <= b.right && b.x <= a.right && a.y <= b.bottom && b.y <= a.bottom;
}
export function nib(p: Pick<Point,'p'|'alt'|'az'|'roll'>, stroke: Pick<Stroke,'tool'|'size'|'angle'>) {
  const { tool, size } = stroke;
  if (tool === 'eraser') return { a: size/2, b: size/2, angle: 0 };
  const side = Math.cos(p.alt) ** 2;
  const w = size * (tool === 'marker' ? 0.46 + p.p*0.12 : 0.2 + 0.58*Math.sqrt(p.p));
  return tool === 'marker'
    ? { a: w, b: w*0.56, angle: stroke.angle + p.roll + (side > 0.04 ? p.az : 0) }
    : { a: w*(1 + 1.6*side), b: w*(1 - 0.22*side), angle: p.az + p.roll };
}
type Nib = ReturnType<typeof nib>;
export function support(n: Nib, nx: number, ny: number) {
  const c = Math.cos(n.angle), s = Math.sin(n.angle);
  const u = nx*c + ny*s, v = ny*c - nx*s;
  const d = Math.hypot(n.a*u, n.b*v) || 1;
  const a = n.a*n.a*u/d, b = n.b*n.b*v/d;
  return { x: c*a - s*b, y: s*a + c*b };
}
function steadyPoint(prev: Point, p: Point, next: Point, zoom: number): Point {
  const dt1=p.t-prev.t, dt2=next.t-p.t;
  if (dt1<=0 || dt2<=0 || dt1>40 || dt2>40) return p;
  const ax=p.x-prev.x, ay=p.y-prev.y, bx=next.x-p.x, by=next.y-p.y;
  const a=Math.hypot(ax,ay), b=Math.hypot(bx,by);
  const speed=zoom*Math.max(a/dt1,b/dt2);
  if (!a || !b || speed>=0.5) return p;
  const cosine=(ax*bx+ay*by)/(a*b);
  if (cosine<=0.5) return p;
  // Correct only across the stroke, keeping along-stroke motion and pressure timing intact.
  const dx=ax+bx, dy=ay+by, length=Math.hypot(dx,dy);
  const offset=(ax*dy-ay*dx)/length;
  const weight=(1-speed/0.5)*(cosine-0.5);
  const shift=Math.sign(offset)*Math.min(Math.abs(offset)*weight,0.45/zoom);
  return shift ? {...p,x:p.x-dy/length*shift,y:p.y+dx/length*shift} : p;
}
export function* inkPoints(stroke: Stroke, start=0, end=stroke.points.length) {
  const {points,stabilizeZoom}=stroke;
  for (let i=start;i<end;i++) {
    yield stabilizeZoom && i>0 && i+1<points.length
      ? steadyPoint(points[i-1],points[i],points[i+1],stabilizeZoom) : points[i];
  }
}
// Join the actual angled contact ellipses so narrow corners survive sparse input.
export function inkPath(stroke: Stroke, points: Iterable<Point> = inkPoints(stroke)): Path2D {
  const path = new Path2D();
  let prev: Point | undefined, oldNib: Nib | undefined;
  for (const p of points) {
    const n = nib(p, stroke);
    if (prev && oldNib) {
      const dx = p.x-prev.x, dy = p.y-prev.y, length = Math.hypot(dx,dy);
      if (length) {
        const l = support(oldNib,-dy/length,dx/length), r = support(n,-dy/length,dx/length);
        path.moveTo(prev.x+l.x,prev.y+l.y); path.lineTo(prev.x-l.x,prev.y-l.y);
        path.lineTo(p.x-r.x,p.y-r.y); path.lineTo(p.x+r.x,p.y+r.y); path.closePath();
      }
    }
    path.moveTo(p.x+n.a*Math.cos(n.angle), p.y+n.a*Math.sin(n.angle));
    path.ellipse(p.x,p.y,n.a,n.b,n.angle,0,Math.PI*2);
    path.closePath();
    prev = p; oldNib = n;
  }
  return path;
}
// Stable object IDs are also sync keys. Lift transformed ink past existing
// erasers without changing its identity or bypassing future erasures.
export function paintOrder(s:Item){
  return 'afterEraser' in s && s.afterEraser || s.id;
}
export function comparePaint(a:Item,b:Item){
  return paintOrder(a).localeCompare(paintOrder(b)) ||
    Number('afterEraser' in a && !!a.afterEraser)-Number('afterEraser' in b && !!b.afterEraser) ||
    a.id.localeCompare(b.id);
}

export function drawStroke(ctx:RasterContext,s:Stroke,path=s.shape ? shapePath(s.shape) : inkPath(s)) {
  if(s.erasures?.length){
    // Isolate destination-out to this stroke, including on PDF export.
    const m=ctx.getTransform(),box=strokeBounds(s);
    const x=Math.max(0,Math.floor(m.a*box.x+m.e)-1),y=Math.max(0,Math.floor(m.d*box.y+m.f)-1);
    const right=Math.min(ctx.canvas.width,Math.ceil(m.a*box.right+m.e)+1);
    const bottom=Math.min(ctx.canvas.height,Math.ceil(m.d*box.bottom+m.f)+1);
    if(right<=x || bottom<=y)return;
    const layer=raster();layer.width=right-x;layer.height=bottom-y;
    const local=rasterContext(layer);
    local.setTransform(m.a,m.b,m.c,m.d,m.e-x,m.f-y);
    drawStroke(local,{...s,erasures:undefined},path);
    for(const mask of s.erasures)drawStroke(local,{size:mask.size,points:mask.points,id:'',tool:'eraser',angle:0});
    ctx.save();ctx.resetTransform();composite(ctx,s.tool);ctx.globalAlpha=1;
    ctx.drawImage(layer,x,y);ctx.restore();
    layer.width=layer.height=1;
    return;
  }
  composite(ctx,s.tool);
  const color=pigment(ctx,s.tool,s.color);
  if(s.shape){
    const contact=nib(s.points[Math.floor(s.points.length/2)],s);
    ctx.strokeStyle=color;ctx.lineWidth=2*Math.sqrt(contact.a*contact.b);
    ctx.lineCap='round';ctx.lineJoin='round';ctx.stroke(path);
  }else{ctx.fillStyle=color;ctx.fill(path);}
}
export function composite(ctx: RasterContext, tool: Tool) {
  ctx.globalAlpha = tool === 'marker' ? 0.46 : 1;
  ctx.globalCompositeOperation = tool === 'eraser' ? 'destination-out' : tool === 'marker' ? 'multiply' : 'source-over';
}
export function graphitePixels(hex:string) {
  const rgb=[1,3,5].map(i=>parseInt(hex.slice(i,i+2),16));
  const pixels=new Uint8ClampedArray(32*32*4);
  let seed=42;
  for(let i=0;i<pixels.length;i+=4){
    seed=(Math.imul(seed,1664525)+1013904223)>>>0;
    const grain=(seed>>>24)%42-11;
    pixels.set([rgb[0]+grain,rgb[1]+grain,rgb[2]+grain,255],i);
  }
  return pixels;
}
const graphite=new Map<string,CanvasPattern>();
export function pigment(ctx: RasterContext, tool: Tool, color?:string) {
  if (tool === 'marker') return color ?? '#f1d53c';
  if (tool === 'eraser') return '#000';
  const hex=color?.toLowerCase() ?? '#282828';
  let pattern=graphite.get(hex);
  if (!pattern) {
    const tile = raster();
    tile.width = tile.height = 32;
    const painter = rasterContext(tile);
    painter.putImageData(new ImageData(graphitePixels(hex),32,32),0,0);
    pattern=ctx.createPattern(tile,'repeat')!;
    if(graphite.size>=16)graphite.delete(graphite.keys().next().value!);
    graphite.set(hex,pattern);
  }
  return pattern;
}
export function validateBackup(value: unknown): Item[] {
  const v = value as { format?: string; version?: number; strokes?: Item[] } | null;
  if (v?.format !== 'miles-write' || (v.version !== 1 && v.version !== 2 && v.version !== 3 && v.version !== 4) || !Array.isArray(v.strokes) || v.strokes.length > 100000) throw Error(tr("文件格式不受支持"));
  const within = (n: number, min: number, max: number) => Number.isFinite(n) && n >= min && n <= max;
  let count = 0;
  for (const s of v.strokes) {
    if(!s || typeof s.id!=='string' || !/^[\w-]{1,96}$/.test(s.id))throw Error(tr("画布对象无效"));
    if(s.tool==='document'){
      if((v.version!==3 && v.version!==4) || !validDocument(s,v.version===4))throw Error(tr("文档数据无效"));
      continue;
    }
    if(s.color!==undefined && !validColor(s.color))throw Error(tr("颜色无效"));
    if(s.tool==='text'){
      if(!within(s.x,-1e10,1e10) || !within(s.y,-1e10,1e10) || !within(s.size,8,96) || !within(s.width,32,4096) ||
         (s.rotation!==undefined && !within(s.rotation,-Math.PI,Math.PI)) ||
         !validColor(s.color) || typeof s.text!=='string' || s.text.length>16000 || (count+=s.text.length)>1500000)throw Error(tr("文本数据无效"));
      continue;
    }
    if(s.book!==undefined){
      const b=s.book;
      if(!b || typeof b.id!=='string' || !/^[\w-]{1,96}$/.test(b.id) || !Number.isInteger(b.page) ||
        !within(b.page,1,99999) || !within(b.scale,1e-6,100) || !within(b.rotation,-Math.PI,Math.PI) ||
        !within(b.x,-1e10,1e10) || !within(b.y,-1e10,1e10) || s.erasures || s.afterEraser || s.group)throw Error(tr('笔划数据无效'));
    }
    if (typeof s.tool !== 'string' || !Object.hasOwn(limits,s.tool) ||
        !within(s.size, .05, 1024) || !within(s.angle,-Math.PI*2,Math.PI*2) ||
        (s.shape!==undefined && (s.tool==='eraser' || !validShape(s.shape))) ||
        (s.group!==undefined && (s.tool==='eraser' || typeof s.group!=='string' || !/^[\w-]{1,96}$/.test(s.group))) ||
        (s.stabilizeZoom!==undefined && (s.tool!=='pencil' || !within(s.stabilizeZoom,0.125,8))) ||
        (s.afterEraser!==undefined && (s.tool==='eraser' || typeof s.afterEraser!=='string' || !/^[\w-]{1,96}$/.test(s.afterEraser))) ||
        (s.erasures!==undefined && (!s.afterEraser || !Array.isArray(s.erasures) || s.erasures.length>100000))) throw Error(tr("笔划数据无效"));
    for(const part of [s,...s.erasures??[]]){
      if(!part || !within(part.size,.05,1024) || !Array.isArray(part.points) || !part.points.length || (count += part.points.length) > 1500000) throw Error(tr("笔划数据无效"));
      for (const p of part.points) if (!p || !within(p.x,-1e10,1e10) || !within(p.y,-1e10,1e10) ||
        !Number.isFinite(p.t) || !within(p.p,0,1) || !within(p.alt,0,Math.PI/2+0.00001) ||
        !within(p.az,-Math.PI*2,Math.PI*2) || !within(p.roll,0,Math.PI*2)) throw Error(tr("采样数据无效"));
    }
  }
  if (new Set(v.strokes.map(s=>s.id)).size !== v.strokes.length) throw Error(tr("文件内含重复笔划"));
  return v.strokes;
}
