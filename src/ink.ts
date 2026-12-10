export type Tool = 'pencil' | 'eraser' | 'marker';
export type Point = { x: number; y: number; t: number; p: number; alt: number; az: number; roll: number };
export type Stroke = { id: string; tool: Tool; size: number; angle: number; points: Point[] };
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
export function overlap(a: Box, b: Box) {
  return a.x <= b.right && b.x <= a.right && a.y <= b.bottom && b.y <= a.bottom;
}
export function nib(p: Point, stroke: Pick<Stroke,'tool'|'size'|'angle'>) {
  const { tool, size } = stroke;
  if (tool === 'eraser') return { a: size/2, b: size/2, angle: 0 };
  const side = Math.cos(p.alt) ** 2;
  const w = size * (tool === 'marker' ? 0.46 + p.p*0.12 : 0.2 + 0.58*Math.sqrt(p.p));
  return tool === 'marker'
    ? { a: w, b: w*0.56, angle: stroke.angle + p.roll + (side > 0.04 ? p.az : 0) }
    : { a: w*(1 + 1.6*side), b: w*(1 - 0.22*side), angle: p.az + p.roll };
}
type Nib = ReturnType<typeof nib>;
function support(n: Nib, nx: number, ny: number) {
  const c = Math.cos(n.angle), s = Math.sin(n.angle);
  const u = nx*c + ny*s, v = ny*c - nx*s;
  const d = Math.hypot(n.a*u, n.b*v) || 1;
  const a = n.a*n.a*u/d, b = n.b*n.b*v/d;
  return { x: c*a - s*b, y: s*a + c*b };
}
// Join the actual angled contact ellipses so narrow corners survive sparse input.
export function inkPath(stroke: Stroke, points: Point[] = stroke.points): Path2D {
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
export function composite(ctx: CanvasRenderingContext2D, tool: Tool) {
  ctx.globalAlpha = tool === 'marker' ? 0.46 : 1;
  ctx.globalCompositeOperation = tool === 'eraser' ? 'destination-out' : tool === 'marker' ? 'multiply' : 'source-over';
}
let graphite: CanvasPattern | undefined;
export function pigment(ctx: CanvasRenderingContext2D, tool: Tool) {
  if (tool === 'marker') return '#f1d53c';
  if (tool === 'eraser') return '#000';
  if (!graphite) {
    const tile = document.createElement('canvas');
    tile.width = tile.height = 32;
    const painter = tile.getContext('2d')!;
    const img = painter.createImageData(32,32);
    let seed = 42;
    for (let i=0; i<img.data.length; i+=4) {
      seed = (Math.imul(seed,1664525) + 1013904223) >>> 0;
      const tone = 29 + (seed >>> 24) % 42;
      img.data.set([tone,tone,tone,255],i);
    }
    painter.putImageData(img,0,0);
    graphite = ctx.createPattern(tile,'repeat')!;
  }
  return graphite;
}
export function validateBackup(value: unknown): Stroke[] {
  const v = value as { format?: string; version?: number; strokes?: Stroke[] } | null;
  if (v?.format !== 'miles-write' || v.version !== 1 || !Array.isArray(v.strokes) || v.strokes.length > 100000) throw Error('文件格式不受支持');
  const within = (n: number, min: number, max: number) => Number.isFinite(n) && n >= min && n <= max;
  let count = 0;
  for (const s of v.strokes) {
    if (!s || typeof s.tool !== 'string' || !Object.hasOwn(limits,s.tool) || typeof s.id !== 'string' || !/^[\w-]{1,96}$/.test(s.id) ||
        !within(s.size, limits[s.tool][0], limits[s.tool][1]) || !within(s.angle,-Math.PI*2,Math.PI*2) ||
        !Array.isArray(s.points) || !s.points.length || (count += s.points.length) > 1500000) throw Error('笔划数据无效');
    for (const p of s.points) if (!p || !within(p.x,-1e10,1e10) || !within(p.y,-1e10,1e10) ||
      !Number.isFinite(p.t) || !within(p.p,0,1) || !within(p.alt,0,Math.PI/2+0.00001) ||
      !within(p.az,-Math.PI*2,Math.PI*2) || !within(p.roll,0,Math.PI*2)) throw Error('采样数据无效');
  }
  if (new Set(v.strokes.map(s=>s.id)).size !== v.strokes.length) throw Error('文件内含重复笔划');
  return v.strokes;
}
