import { cacheBudget } from '../render/cache-budget';
import { raster, rasterContext, type Raster, type RasterContext } from '../render/raster';
import { textBounds, paintText } from '../text/text';
import { shapePath } from '../ink/shapes';
import { comparePaint, paintOrder, drawStroke, inkPath, overlap, strokeBounds } from '../ink/ink';
import type { DocumentItem } from '../documents/documents';
import type { Box, Camera, InkItem, Item, Stroke } from '../ink/ink';

const tileSize = 512, cellSize = 512;
type Entry = { stroke: InkItem; box: Box; path?: Path2D };
export type Tile = { canvas: Raster; box: Box; revision: number; damage?:Box; pending?:Entry[] };
function cells(box: Box): string[] | null {
  const x1 = Math.floor(box.x/cellSize), x2 = Math.floor(box.right/cellSize);
  const y1 = Math.floor(box.y/cellSize), y2 = Math.floor(box.bottom/cellSize);
  if ((x2-x1+1)*(y2-y1+1) > 256) return null;
  const keys: string[] = [];
  for (let y=y1;y<=y2;y++) for (let x=x1;x<=x2;x++) keys.push(x+','+y);
  return keys;
}
export function surface() { return document.createElement('canvas'); }
export type TileAddress={x:number;y:number;scale:number};
export class Scene {
  revision=0;
  private get limit(){return typeof document==='undefined'?cacheBudget.worker:cacheBudget.main;}
  onEdit?:(id:string,item:InkItem|null)=>void;
  private latestId = '';
  entries = new Map<string,Entry>();
  grid = new Map<string,Set<Entry>>();
  wide = new Set<Entry>();
  tiles = new Map<string,Tile>();
  documents = new Map<string,DocumentItem>();
  inBox(box:Box){
    const keys=cells(box);
    const found=keys?new Set(this.wide):new Set(this.entries.values());
    for(const key of keys??[])for(const entry of this.grid.get(key)??[])found.add(entry);
    return [...found].filter(e=>overlap(box,e.box));
  }
  // Page annotations are persistent board items, outside the global tile and eraser grid.
  bookInk=new Map<string,Stroke>();
  get(id:string) { return this.bookInk.get(id) ?? this.documents.get(id) ?? this.entries.get(id)?.stroke; }
  all():Item[] { return [...this.documents.values(), ...this.bookInk.values(), ...Array.from(this.entries.values(),e=>e.stroke)].sort((a,b)=>a.id.localeCompare(b.id)); }
  set(stroke: Item, visible: boolean) {
    if(stroke.tool==='document'){
      if(visible)this.documents.set(stroke.id,stroke);
      else this.documents.delete(stroke.id);
      return;
    }
    if(stroke.tool!=='text' && stroke.book){
      if(visible)this.bookInk.set(stroke.id,stroke);
      else this.bookInk.delete(stroke.id);
      return;
    }
    const old = this.entries.get(stroke.id);
    if (visible === !!old) return;
    this.revision++;
    const entry = old ?? {stroke,box:stroke.tool==='text'?textBounds(stroke):strokeBounds(stroke)};
    const keys = cells(entry.box);
    if (visible) {
      this.entries.set(stroke.id,entry);
      if (!keys) this.wide.add(entry);
      else for (const key of keys) {
        if (!this.grid.has(key)) this.grid.set(key,new Set());
        this.grid.get(key)!.add(entry);
      }
    } else {
      this.entries.delete(stroke.id); this.wide.delete(entry);
      for (const key of keys ?? []) {
        const bucket = this.grid.get(key);
        bucket?.delete(entry);
        if (!bucket?.size) this.grid.delete(key);
      }
    }
    const append = visible && paintOrder(stroke).localeCompare(this.latestId)>0;
    if (append) this.latestId=paintOrder(stroke);
    for (const [key,tile] of this.tiles) if (overlap(tile.box,entry.box)) {
      // A pinch leaves cached tiles at several resolutions. Defer appends
      // until each tile is actually needed instead of painting every scale
      // on the input thread at pen-up. Non-append edits invalidate the tile.
      if (append) (tile.pending ??= []).push(entry);
      else this.dropTile(key);
    }
    this.onEdit?.(stroke.id,visible?stroke:null);
    return entry.box;
  }
  private drawEntry(ctx: RasterContext, entry: Entry) {
    const s=entry.stroke;
    if(s.tool==='text'){paintText(ctx,s);return;}
    drawStroke(ctx,s,entry.path ??= s.shape ? shapePath(s.shape) : inkPath(s));
  }
  private dropTile(key: string) {
    const tile=this.tiles.get(key)!;
    // A visible tile may be invalidated by an edit just outside the prepared
    // viewport. Keep its last pixels until the compositor replaces the node.
    if(!('parentElement' in tile.canvas && tile.canvas.parentElement))tile.canvas.width=tile.canvas.height=1;
    this.tiles.delete(key);
  }
  // Only cache a worker result if neither the scene nor this tile changed.
  cacheBitmap({x,y,scale}:TileAddress,bitmap:ImageBitmap){
    const key=[scale,x,y].join('/');
    if(this.tiles.has(key))return;
    const span=tileSize/scale,canvas=raster();
    canvas.width=canvas.height=tileSize;
    const ctx=rasterContext(canvas);
    ctx.drawImage(bitmap,0,0);
    ctx.setTransform(scale,0,0,scale,-x*tileSize,-y*tileSize);
    this.retain(key,{canvas,revision:0,box:{x:x*span,y:y*span,right:(x+1)*span,bottom:(y+1)*span}});
  }
  // The next zoom-out level covers the current view and its immediate
  // neighbors. Match the world lattice used by eachTile.
  warmTiles(camera:Camera,dpr:number,w:number,h:number){
    const scale=2**Math.round(Math.log2(camera.zoom))*dpr/2;
    const span=tileSize/scale;
    const x=(camera.x+w/(2*camera.zoom))/span,y=(camera.y+h/(2*camera.zoom))/span;
    // Do not seed tiles already occupied by the current visible level.
    const candidates:TileAddress[]=[];
    for(let j=Math.floor(y-h/camera.zoom/span);j<=Math.floor(y+h/camera.zoom/span);j++){
      for(let i=Math.floor(x-w/camera.zoom/span);i<=Math.floor(x+w/camera.zoom/span);i++){
        if(!this.tiles.has([scale,i,j].join('/')))candidates.push({x:i,y:j,scale});
      }
    }
    const distance=(a:TileAddress)=>Math.abs(a.x+.5-x)+Math.abs(a.y+.5-y);
    return candidates.sort((a,b)=>distance(a)-distance(b)).slice(0,Math.min(12,Math.max(0,this.limit-this.tiles.size)));
  }
  tile(x: number, y: number, scale: number) {
    const key = [scale,x,y].join('/');
    let tile = this.tiles.get(key);
    if (tile) {
      if(tile.pending){
        const ctx=rasterContext(tile.canvas);
        for(const entry of tile.pending){
          this.drawEntry(ctx,entry);
          tile.revision++;
          tile.damage={x:Math.max(0,Math.floor((entry.box.x-tile.box.x)*scale)-1),
            y:Math.max(0,Math.floor((entry.box.y-tile.box.y)*scale)-1),
            right:Math.min(tileSize,Math.ceil((entry.box.right-tile.box.x)*scale)+1),
            bottom:Math.min(tileSize,Math.ceil((entry.box.bottom-tile.box.y)*scale)+1)};
        }
        tile.pending=undefined;
      }
      this.tiles.delete(key); this.tiles.set(key,tile); return tile;
    }
    const span = tileSize/scale;
    const box = { x:x*span, y:y*span, right:(x+1)*span, bottom:(y+1)*span };
    const visible=this.inBox(box);
    if(!visible.length)return;
    const canvas = raster(); canvas.width = canvas.height = tileSize;
    const ctx = rasterContext(canvas);
    ctx.setTransform(scale,0,0,scale,-x*tileSize,-y*tileSize);
    for (const e of visible.sort((a,b)=>comparePaint(a.stroke,b.stroke))) {
      this.drawEntry(ctx,e);
    }
    tile={canvas,box,revision:0};
    this.retain(key,tile);
    return tile;
  }
  private retain(key:string,tile:Tile){
    this.tiles.set(key,tile);
    this.trim(tile);
  }
  trim(keep?:Tile){
    if(this.tiles.size>this.limit){
      for(const [oldKey,old] of this.tiles){
        if(old===keep || ('parentElement' in old.canvas && old.canvas.parentElement))continue;
        this.dropTile(oldKey);
        if(this.tiles.size<=this.limit)break;
      }
    }
  }
  eachTile(camera: Camera, dpr: number, area: Box, visit:(tile:Tile|undefined,x:number,y:number,w:number,h:number)=>void, quality=1) {
    const k = camera.zoom*dpr, scale = 2**(Math.ceil(Math.log2(k*quality)*4)/4), span = tileSize/scale;
    const left = Math.floor((area.x/dpr/camera.zoom+camera.x)/span);
    const top = Math.floor((area.y/dpr/camera.zoom+camera.y)/span);
    const right = Math.ceil((area.right/dpr/camera.zoom+camera.x)/span);
    const bottom = Math.ceil((area.bottom/dpr/camera.zoom+camera.y)/span);
    for (let y=top;y<bottom;y++) for (let x=left;x<right;x++) {
      const dx = Math.round((x*span-camera.x)*k), dy = Math.round((y*span-camera.y)*k);
      const w = Math.round(((x+1)*span-camera.x)*k)-dx, h = Math.round(((y+1)*span-camera.y)*k)-dy;
      visit(this.tile(x,y,scale),dx,dy,w,h);
    }
  }
  paint(ctx: RasterContext, camera: Camera, dpr: number, area: Box, smoothing:ImageSmoothingQuality='high') {
    ctx.save(); ctx.imageSmoothingQuality=smoothing; ctx.beginPath(); ctx.rect(area.x,area.y,area.right-area.x,area.bottom-area.y); ctx.clip();
    ctx.clearRect(area.x,area.y,area.right-area.x,area.bottom-area.y);
    this.eachTile(camera,dpr,area,(tile,x,y,w,h)=>{if(tile)ctx.drawImage(tile.canvas,x,y,w,h);});
    ctx.restore();
  }
}
