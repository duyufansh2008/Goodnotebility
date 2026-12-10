import { bounds, composite, inkPath, inkPoints, newId, nib, pigment, predictedTip, union } from './ink';
import type { Box, Camera, Point, Stroke, Tool } from './ink';
import { Scene, surface } from './scene';

type Settings = { tool: Tool; size: number; angle: number };
type XY = {x:number; y:number};
const framePeriod = 1000/120;
const clamp = (n:number, min:number, max:number) => Math.max(min,Math.min(max,n));
export class Drawing {
  scene = new Scene();
  camera: Camera = {x:0,y:0,zoom:1};
  frame = 0;
  ratio = 1;
  active?: Stroke;
  private pointer?: number;
  private poseTime = -Infinity;
  private penTouch?: number;
  private pointerSampleTime = -Infinity;
  private lastEnd = -Infinity;
  private shadowAngle = -Math.PI/3;
  private hideTimer?: ReturnType<typeof setTimeout>;
  private rendered = 0;
  private predicted: Point[] = [];
  private lastPreview?: Box;
  private pendingInk?: Box;
  private maskPixels?: Box;
  private predictionExpiry = -Infinity;
  private mask = surface();
  private scratch = surface();
  private touches = new Map<number,XY>();
  private gesture?: {pos:XY; distance:number; camera:Camera; moving:boolean};
  private ignoreHandsUntil = 0;
  private full = true;
  private quality = 1;
  private sizeDirty = true;
  private nextPaint = 0;
  private lastPaint = -Infinity;
  private cadence = 1000/60;
  private slowFrames = 0;
  private fastFrames = 0;
  private lastScaleChange = -Infinity;
  private settleTimer?: ReturnType<typeof setTimeout>;
  private rect: DOMRect;
  private observer: ResizeObserver;
  private events = new AbortController();
  constructor(private canvas: HTMLCanvasElement, private cursor: HTMLElement,
    private settings: ()=>Settings, private commit: (s:Stroke)=>void, private moved: (c:Camera)=>void) {
    this.rect=canvas.getBoundingClientRect();
    const opts = { signal:this.events.signal };
    canvas.addEventListener('pointerdown',this.down,opts); canvas.addEventListener('pointermove',this.move,opts);
    // Capture may be rejected or lost on rapid Pencil lifts. Terminals can target another element.
    window.addEventListener('pointerup',this.up,{...opts,capture:true});
    window.addEventListener('pointercancel',this.cancel,{...opts,capture:true});
    canvas.addEventListener('pointerenter',e=>{if (!this.active && this.canHover(e)) this.pointerPreview(e,false);},opts);
    if ('onpointerrawupdate' in canvas) canvas.addEventListener('pointerrawupdate',event=>{
      const e=event as PointerEvent;
      if(e.pointerType==='pen') this.pointerPreview(e,!!this.active);
    },opts);
    canvas.addEventListener('pointerleave',e=>{if(this.canHover(e) && !this.active)this.hide();},opts);
    for (const type of ['touchstart','touchmove','touchend','touchcancel'] as const)
      canvas.addEventListener(type,this.stylusTouch,{...opts,passive:false});
    canvas.addEventListener('wheel',this.wheel,{...opts,passive:false});
    window.addEventListener('blur',()=>this.interrupt(),opts);
    document.addEventListener('visibilitychange',()=>{if(document.hidden) this.interrupt();},opts);
    this.observer = new ResizeObserver(()=>{this.sizeDirty=true;this.schedule();}); this.observer.observe(canvas);
    this.schedule();
  }
  dispose() { clearTimeout(this.settleTimer); clearTimeout(this.hideTimer); this.events.abort(); this.observer.disconnect(); cancelAnimationFrame(this.frame); }
  private resize() {
    this.rect=this.canvas.getBoundingClientRect();
    const width=Math.max(1,this.rect.width), height=Math.max(1,this.rect.height);
    // Bound individual backing stores on iPad while supersampling fine ink at rest.
    const ceiling=Math.min((window.devicePixelRatio || 1)*1.5,4,4096/Math.max(width,height),Math.sqrt(9*1024*1024/(width*height)));
    const ratio=Math.min(ceiling,Math.max(1,ceiling*this.quality));
    const w=Math.max(1,Math.round(width*ratio)), h=Math.max(1,Math.round(height*ratio));
    if(this.canvas.width===w && this.canvas.height===h && ratio===this.ratio) return;
    this.ratio=ratio;
    this.canvas.width=this.mask.width=w; this.canvas.height=this.mask.height=h;
    this.rendered=0; this.lastPreview=undefined; this.maskPixels=undefined;
    this.full=true;
  }
  changed() {
    this.full=true;
    this.rendered=0;
    this.moved({...this.camera}); this.schedule();
  }
  setStroke(stroke:Stroke,visible:boolean) {
    const area=this.scene.set(stroke,visible);
    if(area){this.pendingInk=union(this.pendingInk,area);this.schedule();}
  }
  hide() { clearTimeout(this.hideTimer); this.cursor.hidden = true; }
  private schedule() {
    if(this.frame)return;
    const requested=performance.now();
    const render=(now:number)=>{
      if(now+0.5<this.nextPaint){this.frame=requestAnimationFrame(render);return;}
      this.frame=0;
      this.nextPaint=(now-this.nextPaint<framePeriod ? this.nextPaint : now)+framePeriod;
      const interval=now-this.lastPaint, waiting=requested-this.lastPaint;
      this.lastPaint=now;
      if(interval>=7 && interval<=18) this.cadence=Math.min(this.cadence,Math.max(framePeriod,interval));
      const resized=this.sizeDirty;
      const start=performance.now();
      if(resized){this.resize();this.sizeDirty=false;}
      if(this.predicted.length && performance.now()>=this.predictionExpiry)this.predicted=[];
      this.paint();
      if(this.predicted.length)this.schedule();
      const cost=performance.now()-start;
      const missed=waiting<this.cadence*0.8 && interval>this.cadence*1.5 && interval<100;
      if(!resized){
        this.slowFrames=cost>this.cadence*0.85 || missed ? this.slowFrames+1 : 0;
        this.fastFrames=!missed && cost<this.cadence*0.45 ? this.fastFrames+1 : 0;
        if(now-this.lastScaleChange>250){
          if(this.slowFrames>=3 && this.quality>0.5) this.setQuality(this.quality-0.125);
          else if(this.fastFrames>=24 && this.quality<1) this.setQuality(this.quality+0.125);
        }
      }
      clearTimeout(this.settleTimer);
      if(this.quality<1) this.settleTimer=setTimeout(()=>this.setQuality(1),250);
    };
    this.frame=requestAnimationFrame(render);
  }
  private setQuality(value:number) {
    this.quality=value; this.lastScaleChange=performance.now();
    this.slowFrames=this.fastFrames=0; this.sizeDirty=true; this.schedule();
  }
  private local(e: {clientX:number; clientY:number}): XY {
    return {x:e.clientX-this.rect.left,y:e.clientY-this.rect.top};
  }
  private sample(e: PointerEvent, pos:XY, lastPressure?: number): Point {
    let alt = e.altitudeAngle, az = e.azimuthAngle;
    if (!Number.isFinite(alt) || !Number.isFinite(az) || (alt === Math.PI/2 && (e.tiltX || e.tiltY))) {
      const tx = Math.tan(e.tiltX*Math.PI/180), ty = Math.tan(e.tiltY*Math.PI/180);
      alt = Math.atan2(1,Math.hypot(tx,ty)); az = Math.atan2(ty,tx);
    }
    return { x:this.camera.x+pos.x/this.camera.zoom, y:this.camera.y+pos.y/this.camera.zoom, t:e.timeStamp,
      p:clamp(lastPressure ?? e.pressure,0,1),
      alt:clamp(alt,0,Math.PI/2), az, roll:clamp(e.twist || 0,0,359)*Math.PI/180 };
  }
  private preview(p:Point, pos:XY, contact:boolean) {
    if(p.t<this.poseTime)return;
    this.poseTime=p.t;
    clearTimeout(this.hideTimer);
    const s=this.settings(), n=nib(p,s), style=this.cursor.style;
    if (p.alt<Math.PI/2 || p.az!==0) this.shadowAngle=p.az;
    this.cursor.hidden=false;
    this.cursor.dataset.tool=s.tool;
    this.cursor.dataset.contact=String(contact);
    style.transform='translate3d('+pos.x+'px,'+pos.y+'px,0)';
    style.setProperty('--tip-w',Math.max(3,n.a*2*this.camera.zoom)+'px');
    style.setProperty('--tip-h',Math.max(3,n.b*2*this.camera.zoom)+'px');
    style.setProperty('--tip-angle',n.angle+'rad');
    style.setProperty('--barrel-angle',this.shadowAngle+'rad');
    style.setProperty('--barrel-length',(36+72*Math.cos(p.alt))+'px');
  }
  private canHover(e:PointerEvent) {
    // Some iPad hover packets have mouse semantics, even with a Pencil nearby.
    return e.pointerType==='pen' || (e.pointerType==='mouse' && !e.buttons && navigator.maxTouchPoints>0);
  }
  private pointerPreview(e:PointerEvent,contact:boolean,samples=e.getCoalescedEvents?.() ?? []) {
    const last=samples.at(-1);
    const neutral=!e.tiltX && !e.tiltY && !e.azimuthAngle && (e.altitudeAngle===undefined || e.altitudeAngle===Math.PI/2);
    const pose=last && (last.timeStamp>e.timeStamp || neutral) ? last : e;
    const pos=this.local(e), p=this.sample(pose,pos,contact ? undefined : 0.5);
    p.t=Math.max(e.timeStamp,pose.timeStamp);
    this.preview(p,pos,contact);
  }
  private capture(id:number) {
    try {this.canvas.setPointerCapture(id);}
    catch(error) {if(!(error instanceof DOMException && error.name==='NotFoundError'))throw error;}
  }
  private begin(p:Point, pos:XY, pointer?:number) {
    this.finish();
    this.touches.clear(); this.gesture=undefined;
    this.pointer=pointer; this.poseTime=-Infinity;
    this.active={...this.settings(),id:newId(),points:[p]};
    if(this.active.tool==='pencil') this.active.stabilizeZoom=this.camera.zoom;
    this.rendered=0; this.lastPreview=undefined; this.predicted=[];
    this.preview(p,pos,true); this.schedule();
  }
  private sameStart(p:Point) {
    const first=this.active?.points[0];
    return first && Math.abs(first.t-p.t)<50 &&
      Math.hypot(first.x-p.x,first.y-p.y)*this.camera.zoom<7;
  }
  private down = (e:PointerEvent) => {
    if (e.pointerType==='touch') {
      if (this.active || this.touches.size>=2 || this.palm(e)) return;
      this.touches.set(e.pointerId,this.local(e)); this.capture(e.pointerId); this.startGesture(); return;
    }
    if (e.pointerType!=='pen' || (e.button!==0 && e.button!==-1)) return;
    const pos=this.local(e), p=this.sample(e,pos);
    if(this.penTouch!==undefined && this.pointer===undefined && this.sameStart(p)) this.pointer=e.pointerId;
    else this.begin(p,pos,e.pointerId);
    this.pointerSampleTime=e.timeStamp;
    this.capture(e.pointerId);
  };
  // WebKit can supply a stylus Touch even when the corresponding Pointer sequence is incomplete.
  private stylusTouch = (event:TouchEvent) => {
    type PencilTouch = Touch & {touchType?:string; force?:number; altitudeAngle?:number; azimuthAngle?:number};
    for(const touch of Array.from(event.changedTouches) as PencilTouch[]) {
      if(touch.touchType!=='stylus')continue;
      if(event.cancelable)event.preventDefault();
      const pos=this.local(touch), last=this.active?.points.at(-1);
      const p:Point={x:this.camera.x+pos.x/this.camera.zoom,y:this.camera.y+pos.y/this.camera.zoom,t:event.timeStamp,
        p:clamp(touch.force ?? 0.5,0,1),alt:clamp(touch.altitudeAngle ?? Math.PI/2,0,Math.PI/2),
        az:touch.azimuthAngle ?? 0,roll:last?.roll ?? 0};
      if(event.type==='touchstart') {
        const paired=this.pointer!==undefined && this.penTouch===undefined && this.sameStart(p);
        if(!paired) this.begin({...p,roll:0},pos);
        this.penTouch=touch.identifier;
      } else if(this.active && this.penTouch===touch.identifier && p.t>=this.active.points[0].t) {
        if(event.type==='touchmove') {
          // A fresh native pose can arrive between two Pointer Events with identical coordinates.
          if(Number.isFinite(touch.azimuthAngle))this.preview(p,pos,true);
          if(this.pointer!==undefined && p.t-this.pointerSampleTime<32)continue;
          this.active.points.push(p);this.predicted=[];this.schedule();
        } else {
          if(event.type==='touchend' && last && (p.x!==last.x || p.y!==last.y))
            this.active.points.push({...p,p:p.p || last.p});
          this.lastEnd=p.t;this.finish();
        }
      }
    }
  };
  private append(e:PointerEvent, ending=false, real=e.getCoalescedEvents?.() ?? []) {
    const stroke=this.active!;
    // Some engines include the parent as the final sample. Never draw it twice.
    const all=[...real,e];
    const at=(sample:PointerEvent)=>this.local(sample);
    for (const sample of all) {
      const prev=stroke.points.at(-1)!;
      const p=this.sample(sample,at(sample),ending && sample.pressure===0 ? prev.p : undefined);
      if (p.t<prev.t || (p.x===prev.x && p.y===prev.y && p.p===prev.p && p.az===prev.az && p.alt===prev.alt && p.roll===prev.roll)) continue;
      stroke.points.push(p);
    }
    const future=ending ? [] : (e.getPredictedEvents?.() ?? []).map(p=>this.sample(p,at(p)));
    this.predicted=predictedTip(stroke.points,future,this.cadence,this.camera.zoom);
    // Give the short forecast one presentation opportunity, even when its distance was clipped.
    if(this.predicted.length) this.predictionExpiry=e.timeStamp+2*this.cadence;
  }
  private move = (e:PointerEvent) => {
    if (e.pointerType==='touch') {
      if (this.touches.has(e.pointerId)) {
        if(this.palm(e)){this.touches.delete(e.pointerId);this.startGesture();}
        else {this.touches.set(e.pointerId,this.local(e));this.updateGesture();}
      }
      return;
    }
    if(e.pointerType!=='pen'){
      if(!this.active && this.canHover(e))this.pointerPreview(e,false);
      return;
    }
    const contact=!!(e.buttons&1) || e.pressure>0;
    const pos=this.local(e), p=this.sample(e,pos);
    if(contact && !this.active && p.t>=this.lastEnd) this.begin(p,pos,e.pointerId);
    if(contact && this.active && this.pointer===undefined && this.penTouch!==undefined) this.pointer=e.pointerId;
    if (e.pointerId===this.pointer && this.active && p.t>=this.active.points[0].t) {
      if(!contact){this.lastEnd=p.t;this.finish();this.pointerPreview(e,false);return;}
      const samples=e.getCoalescedEvents?.() ?? [];
      this.pointerPreview(e,true,samples);
      this.pointerSampleTime=p.t;this.append(e,false,samples);this.schedule();
    } else if (!this.active) this.pointerPreview(e,false);
  };
  private up = (e:PointerEvent) => {
    if (e.pointerType==='touch') { if(this.touches.delete(e.pointerId))this.startGesture(); return; }
    if (e.pointerType!=='pen' || e.pointerId!==this.pointer || !this.active || e.timeStamp<this.active.points[0].t) return;
    this.append(e,true); this.lastEnd=e.timeStamp; this.finish();
  };
  private cancel = (e:PointerEvent) => {
    if (this.touches.delete(e.pointerId)) this.startGesture();
    if (e.pointerType==='pen' && e.pointerId===this.pointer && this.active && e.timeStamp>=this.active.points[0].t) {this.lastEnd=e.timeStamp;this.finish();}
  };
  private interrupt() { this.finish(); this.touches.clear(); this.gesture=undefined; this.hide(); }
  private finish() {
    if (!this.active) return;
    if(this.lastPreview)this.pendingInk=union(this.pendingInk,this.lastPreview);
    const s=this.active; this.active=undefined; this.pointer=undefined; this.penTouch=undefined;this.pointerSampleTime=-Infinity; this.predicted=[]; this.lastPreview=undefined;
    this.ignoreHandsUntil=performance.now()+220;
    this.commit(s); this.schedule();
    this.hideTimer=setTimeout(()=>this.hide(),140);
  }
  private palm(e:PointerEvent) {
    const major=Math.max(e.width,e.height), minor=Math.min(e.width,e.height);
    return major>=44 || minor>=32 || (performance.now()<this.ignoreHandsUntil && major>=24);
  }
  private pair() {
    const [a,b]=this.touches.values();
    return a && b ? {pos:{x:(a.x+b.x)/2,y:(a.y+b.y)/2},distance:Math.max(1,Math.hypot(a.x-b.x,a.y-b.y))} : a ? {pos:a,distance:0} : undefined;
  }
  private startGesture() {
    const pair=this.pair();
    this.gesture=pair ? {...pair,camera:{...this.camera},moving:false} : undefined; this.hide();
  }
  private updateGesture() {
    const pair=this.pair(), g=this.gesture;
    if (!g || !pair) return;
    if(!g.distance && !g.moving && Math.hypot(pair.pos.x-g.pos.x,pair.pos.y-g.pos.y)<4)return;
    g.moving=true;
    const z=g.distance ? clamp(g.camera.zoom*pair.distance/g.distance,0.125,8) : g.camera.zoom;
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
  private pixels(box:Box):Box {
    const {x,y,zoom}=this.camera, k=this.ratio*zoom;
    return {x:Math.max(0,Math.floor((box.x-x)*k)-2),y:Math.max(0,Math.floor((box.y-y)*k)-2),
      right:Math.min(this.canvas.width,Math.ceil((box.right-x)*k)+2),bottom:Math.min(this.canvas.height,Math.ceil((box.bottom-y)*k)+2)};
  }
  private paint() {
    const ctx=this.canvas.getContext('2d')!, {x,y,zoom}=this.camera, k=this.ratio*zoom, s=this.active;
    const screen={x:0,y:0,right:this.canvas.width,bottom:this.canvas.height};
    const full=this.full;
    let dirty=this.pendingInk;
    this.full=false; this.pendingInk=undefined;
    if(full)this.scene.paint(ctx,this.camera,this.ratio,screen);
    if (!s) {
      if(!full && dirty){
        const area=this.pixels(dirty);
        if(area.right>area.x && area.bottom>area.y)this.scene.paint(ctx,this.camera,this.ratio,area);
      }
      return;
    }
    const mask=this.mask.getContext('2d')!;
    if(this.rendered===0 && this.maskPixels){
      const b=this.maskPixels;
      mask.clearRect(b.x,b.y,b.right-b.x,b.bottom-b.y); this.maskPixels=undefined;
    }
    // The latest real sample is visible immediately, but settles only when its neighbor arrives.
    const stable=s.stabilizeZoom ? Math.max(1,s.points.length-1) : s.points.length;
    if (stable>this.rendered) {
      const slice=[...inkPoints(s,Math.max(0,this.rendered-1),stable)];
      const real=bounds(slice,s.size), pixels=this.pixels(real);
      dirty=union(dirty,real);
      if(pixels.right>pixels.x && pixels.bottom>pixels.y)this.maskPixels=union(this.maskPixels,pixels);
      mask.save(); mask.setTransform(k,0,0,k,-x*k,-y*k); mask.fillStyle=pigment(mask,s.tool);
      mask.fill(inkPath(s,slice)); mask.restore(); this.rendered=stable;
    }
    if(this.lastPreview)dirty=union(dirty,this.lastPreview);
    const tip=stable<s.points.length || this.predicted.length
      ? [...inkPoints(s,stable-1),...this.predicted] : [];
    this.lastPreview=tip.length ? bounds(tip,s.size) : undefined;
    if(this.lastPreview)dirty=union(dirty,this.lastPreview);
    if(!dirty)return;
    const area=this.pixels(dirty);
    const w=area.right-area.x,h=area.bottom-area.y;
    if (w<=0 || h<=0) return;
    if(!full)this.scene.paint(ctx,this.camera,this.ratio,area);
    ctx.save(); composite(ctx,s.tool);
    if (tip.length && s.tool!=='pencil') {
      // Merge the temporary tip into opaque ink before applying marker opacity once.
      const scratch=this.scratch;
      if(scratch.width<w) scratch.width=w;
      if(scratch.height<h) scratch.height=h;
      const temp=scratch.getContext('2d')!;
      temp.clearRect(0,0,w,h); temp.drawImage(this.mask,area.x,area.y,w,h,0,0,w,h);
      temp.save(); temp.setTransform(k,0,0,k,-x*k-area.x,-y*k-area.y); temp.fillStyle=pigment(temp,s.tool);
      temp.fill(inkPath(s,tip)); temp.restore();
      ctx.drawImage(scratch,0,0,w,h,area.x,area.y,w,h);
    } else {
      ctx.drawImage(this.mask,area.x,area.y,w,h,area.x,area.y,w,h);
      if(tip.length) {
        ctx.setTransform(k,0,0,k,-x*k,-y*k); ctx.fillStyle=pigment(ctx,s.tool);
        ctx.fill(inkPath(s,tip));
      }
    }
    ctx.restore();
  }
}
