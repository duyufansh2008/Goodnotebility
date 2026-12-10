import { bounds, composite, inkPath, newId, nib, pigment } from './ink';
import type { Box, Camera, Point, Stroke, Tool } from './ink';
import { Scene, surface } from './scene';

type Settings = { tool: Tool; size: number; angle: number };
type XY = {x:number; y:number};
const clamp = (n:number, min:number, max:number) => Math.max(min,Math.min(max,n));
export class Drawing {
  scene = new Scene();
  camera: Camera = {x:0,y:0,zoom:1};
  frame = 0;
  ratio = 1;
  active?: Stroke;
  private pointer?: number;
  private rendered = 0;
  private predicted: Point[] = [];
  private lastPreview?: Box;
  private mask = surface();
  private scratch = surface();
  private touches = new Map<number,XY>();
  private gesture?: {pos:XY; distance:number; camera:Camera};
  private ignoreHandsUntil = 0;
  private full = true;
  private observer: ResizeObserver;
  private events = new AbortController();
  constructor(private canvas: HTMLCanvasElement, private cursor: HTMLElement,
    private settings: ()=>Settings, private commit: (s:Stroke)=>void, private moved: (c:Camera)=>void) {
    const opts = { signal:this.events.signal };
    canvas.addEventListener('pointerdown',this.down,opts); canvas.addEventListener('pointermove',this.move,opts);
    canvas.addEventListener('pointerup',this.up,opts); canvas.addEventListener('pointercancel',this.cancel,opts);
    canvas.addEventListener('lostpointercapture',this.cancel,opts);
    canvas.addEventListener('pointerleave',()=>this.hide(),opts);
    canvas.addEventListener('wheel',this.wheel,{...opts,passive:false});
    window.addEventListener('blur',()=>this.interrupt(),opts);
    document.addEventListener('visibilitychange',()=>{if(document.hidden) this.interrupt();},opts);
    this.observer = new ResizeObserver(()=>this.resize()); this.observer.observe(canvas);
    this.resize();
  }
  dispose() { this.events.abort(); this.observer.disconnect(); cancelAnimationFrame(this.frame); }
  private resize() {
    if (this.active) this.finish();
    this.ratio = Math.min(window.devicePixelRatio || 1,3);
    this.canvas.width = this.mask.width = Math.max(1,Math.round(this.canvas.clientWidth*this.ratio));
    this.canvas.height = this.mask.height = Math.max(1,Math.round(this.canvas.clientHeight*this.ratio));
    this.changed();
  }
  changed() { this.full = true; this.moved({...this.camera}); this.schedule(); }
  hide() { this.cursor.hidden = true; }
  private schedule() { if (!this.frame) this.frame = requestAnimationFrame(()=>{ this.frame=0; this.paint(); }); }
  private local(e: MouseEvent): XY {
    const rect = this.canvas.getBoundingClientRect();
    return {x:e.clientX-rect.left,y:e.clientY-rect.top};
  }
  private sample(e: PointerEvent, pos:XY, lastPressure?: number): Point {
    let alt = e.altitudeAngle, az = e.azimuthAngle;
    if (!Number.isFinite(alt) || !Number.isFinite(az) || (alt === Math.PI/2 && (e.tiltX || e.tiltY))) {
      const tx = Math.tan(e.tiltX*Math.PI/180), ty = Math.tan(e.tiltY*Math.PI/180);
      alt = Math.atan2(1,Math.hypot(tx,ty)); az = Math.atan2(ty,tx);
    }
    return { x:this.camera.x+pos.x/this.camera.zoom, y:this.camera.y+pos.y/this.camera.zoom, t:e.timeStamp,
      p:clamp(lastPressure ?? (e.pointerType==='mouse' ? 0.5 : e.pressure),0,1),
      alt:clamp(alt,0,Math.PI/2), az, roll:clamp(e.twist || 0,0,359)*Math.PI/180 };
  }
  private hover(e:PointerEvent) {
    if (e.pointerType==='touch') return;
    const s=this.settings(), pos=this.local(e), p=this.sample(e,pos,0.5), n=nib(p,s);
    this.cursor.hidden=false;
    this.cursor.style.width=Math.max(3,n.a*2*this.camera.zoom)+'px';
    this.cursor.style.height=Math.max(3,n.b*2*this.camera.zoom)+'px';
    this.cursor.style.transform='translate('+pos.x+'px,'+pos.y+'px) translate(-50%,-50%) rotate('+n.angle+'rad)';
    this.cursor.dataset.tool=s.tool;
  }
  private down = (e:PointerEvent) => {
    if (e.pointerType==='touch') {
      if (this.active || performance.now()<this.ignoreHandsUntil) return;
      this.touches.set(e.pointerId,this.local(e)); this.canvas.setPointerCapture(e.pointerId); this.startGesture(); return;
    }
    if (this.active || e.button!==0) return;
    this.touches.clear(); this.gesture=undefined; this.hide();
    this.canvas.setPointerCapture(e.pointerId); this.pointer=e.pointerId;
    this.active={...this.settings(),id:newId(),points:[this.sample(e,this.local(e))]};
    this.rendered=0; this.lastPreview=undefined; this.predicted=[];
    this.mask.getContext('2d')!.clearRect(0,0,this.mask.width,this.mask.height);
    this.schedule();
  };
  private append(e:PointerEvent, ending=false) {
    const stroke=this.active!;
    const real=e.getCoalescedEvents?.() ?? [];
    // Some engines include the parent as the final sample. Never draw it twice.
    const all=[...real,e];
    const rect=this.canvas.getBoundingClientRect();
    const at=(sample:PointerEvent)=>({x:sample.clientX-rect.left,y:sample.clientY-rect.top});
    for (const sample of all) {
      const prev=stroke.points.at(-1)!;
      const p=this.sample(sample,at(sample),ending && sample.pressure===0 ? prev.p : undefined);
      if (p.t<prev.t || (p.x===prev.x && p.y===prev.y && p.p===prev.p && p.az===prev.az && p.alt===prev.alt && p.roll===prev.roll)) continue;
      stroke.points.push(p);
    }
    this.predicted=ending ? [] : (e.getPredictedEvents?.() ?? []).filter(p=>p.timeStamp>e.timeStamp && p.timeStamp-e.timeStamp<=24)
      .map(p=>this.sample(p,at(p)));
  }
  private move = (e:PointerEvent) => {
    if (e.pointerType==='touch') {
      if (this.touches.has(e.pointerId)) { this.touches.set(e.pointerId,this.local(e)); this.updateGesture(); }
      return;
    }
    if (e.pointerId===this.pointer && this.active) { this.append(e); this.schedule(); }
    else if (!this.active) this.hover(e);
  };
  private up = (e:PointerEvent) => {
    if (e.pointerType==='touch') { this.touches.delete(e.pointerId); this.startGesture(); return; }
    if (e.pointerId!==this.pointer || !this.active) return;
    this.append(e,true); this.finish();
  };
  private cancel = (e:PointerEvent) => {
    if (this.touches.delete(e.pointerId)) this.startGesture();
    if (e.pointerId===this.pointer) this.finish();
  };
  private interrupt() { this.finish(); this.touches.clear(); this.gesture=undefined; this.hide(); }
  private finish() {
    if (!this.active) return;
    const s=this.active; this.active=undefined; this.pointer=undefined; this.predicted=[]; this.lastPreview=undefined;
    this.ignoreHandsUntil=performance.now()+220;
    this.commit(s); this.full=true; this.schedule();
  }
  private pair() {
    const [a,b]=this.touches.values();
    return a && b ? {pos:{x:(a.x+b.x)/2,y:(a.y+b.y)/2},distance:Math.max(1,Math.hypot(a.x-b.x,a.y-b.y))} : undefined;
  }
  private startGesture() {
    const pair=this.pair();
    this.gesture=pair ? {...pair,camera:{...this.camera}} : undefined; this.hide();
  }
  private updateGesture() {
    const pair=this.pair(), g=this.gesture;
    if (!g || !pair) return;
    const z=clamp(g.camera.zoom*pair.distance/g.distance,0.125,8);
    this.camera={x:g.camera.x+g.pos.x/g.camera.zoom-pair.pos.x/z,y:g.camera.y+g.pos.y/g.camera.zoom-pair.pos.y/z,zoom:z};
    this.changed();
  }
  zoom(z:number, pos:XY={x:this.canvas.clientWidth/2,y:this.canvas.clientHeight/2}) {
    if (this.active) return;
    z=clamp(z,0.125,8);
    this.camera={x:this.camera.x+pos.x/this.camera.zoom-pos.x/z,y:this.camera.y+pos.y/this.camera.zoom-pos.y/z,zoom:z};
    this.hide(); this.changed();
  }
  private wheel=(e:WheelEvent)=>{
    e.preventDefault(); if (this.active) return;
    if (e.ctrlKey || e.metaKey) this.zoom(this.camera.zoom*Math.exp(-e.deltaY*0.012),this.local(e));
    else { const unit=e.deltaMode===1 ? 16 : e.deltaMode===2 ? this.canvas.clientHeight : 1;
      this.camera.x+=e.deltaX*unit/this.camera.zoom; this.camera.y+=e.deltaY*unit/this.camera.zoom; this.changed(); }
  };
  private paint() {
    const ctx=this.canvas.getContext('2d')!, {x,y,zoom}=this.camera, k=this.ratio*zoom, s=this.active;
    const screen={x:0,y:0,right:this.canvas.width,bottom:this.canvas.height};
    if (!s) { if (this.full) this.scene.paint(ctx,this.camera,this.ratio,screen); this.full=false; return; }
    const slice=s.points.slice(Math.max(0,this.rendered-1));
    const dirty=bounds([...slice,...this.predicted],s.size);
    if (this.lastPreview) {dirty.x=Math.min(dirty.x,this.lastPreview.x); dirty.y=Math.min(dirty.y,this.lastPreview.y);
      dirty.right=Math.max(dirty.right,this.lastPreview.right); dirty.bottom=Math.max(dirty.bottom,this.lastPreview.bottom);}
    this.lastPreview=this.predicted.length ? bounds([s.points.at(-1)!,...this.predicted],s.size) : undefined;
    const mask=this.mask.getContext('2d')!;
    if (s.points.length>this.rendered) {
      mask.save(); mask.setTransform(k,0,0,k,-x*k,-y*k); mask.fillStyle=pigment(mask,s.tool);
      mask.fill(inkPath(s,slice)); mask.restore(); this.rendered=s.points.length;
    }
    const area=this.full ? screen : {x:Math.max(0,Math.floor((dirty.x-x)*k)-2),y:Math.max(0,Math.floor((dirty.y-y)*k)-2),
      right:Math.min(screen.right,Math.ceil((dirty.right-x)*k)+2),bottom:Math.min(screen.bottom,Math.ceil((dirty.bottom-y)*k)+2)};
    this.full=false;
    const w=area.right-area.x,h=area.bottom-area.y;
    if (w<=0 || h<=0) return;
    this.scene.paint(ctx,this.camera,this.ratio,area);
    ctx.save(); composite(ctx,s.tool);
    if (this.predicted.length) {
      // Merge the temporary tip into opaque ink before applying marker opacity once.
      const scratch=this.scratch;
      if(scratch.width<w) scratch.width=w;
      if(scratch.height<h) scratch.height=h;
      const temp=scratch.getContext('2d')!;
      temp.clearRect(0,0,w,h); temp.drawImage(this.mask,area.x,area.y,w,h,0,0,w,h);
      temp.save(); temp.setTransform(k,0,0,k,-x*k-area.x,-y*k-area.y); temp.fillStyle=pigment(temp,s.tool);
      temp.fill(inkPath(s,[s.points.at(-1)!,...this.predicted])); temp.restore();
      ctx.drawImage(scratch,0,0,w,h,area.x,area.y,w,h);
    } else ctx.drawImage(this.mask,area.x,area.y,w,h,area.x,area.y,w,h);
    ctx.restore();
  }
}
