import {discardPencil, writingDelivered, finishWriting, metric, navigationDelivered, resetNavigationFps, pencilDelivered, pencilStarted, takePencil} from './render/diagnostics';
import { inkKnot, cueAt, type InkCue } from './ai-gesture';
import type { openPaper } from './render/paper-display';
import { paperQueueLimit } from './render/paper-frame';
import { FramePacing, detailedRendering } from './render/pacing';
import { PencilPreview } from './render/pencil-preview';
import { NavigationPaper } from './render/navigation-paper';
import { powerSaving } from './power';
import { paperPainted, navigationPainted, cameraFrame, prepareGlass, warmGlass, releaseGlass } from './glass';
import { adjustShape, fitShape } from './shapes';
import type { Shape } from './shapes';
import { bounds, composite, drawStroke, inkPath, inkPoints, newId, nib, pigment, predictedTip, strokeBounds, union } from './ink';
import type { Box, Camera, Item, Point, Stroke, Tool } from './ink';
import { Scene, surface } from './scene';
import { prepareMath } from './canvas-math';

type Settings = { tool: Tool; size: number; angle: number; color?:string };
type XY = {x:number; y:number};
const clamp = (n:number, min:number, max:number) => Math.max(min,Math.min(max,n));
type HandPointer={pos:XY;time:number;nativeId?:number};
export class Drawing {
  scene = new Scene();
  camera: Camera = {x:0,y:0,zoom:1};
  frame = 0;
  ratio = 1;
  active?: Stroke;
  private pointer?: number;
  private finger?:{nativeId?:number};
  private tap?: {id:number;pos:XY;time:number;edit:boolean;file?:string};
  onFileTap?:(point:XY,file?:string)=>boolean;
  private panMouse?:number;
  private poseTime = -Infinity;
  private penTouch?: number;
  private pointerSampleTime = -Infinity;
  private lastEnd = -Infinity;
  private holdTimer?: ReturnType<typeof setTimeout>;
  private holdAnchor?: Point;
  private heldShape?: { shape:Shape; anchor:Point };
  private aiTimer?: ReturnType<typeof setTimeout>;
  private aiDue=0;
  private aiCue?:InkCue;
  private consumed=false;
  private recent?:{stroke:Stroke;at:number};
  private pressedMark?:Stroke;
  private nativeHands=false;
  // Touch identifiers and pointer IDs are separate namespaces. Pair at contact
  // start so either stream can advance the same absolute finger position.
  private handPointers=new Map<number,HandPointer>();
  private ignoredHands=new Set<number>();
  private shadow:HTMLElement;
  private tipElement:HTMLElement;
  private positionTime=-Infinity;
  private lastPosition?:XY;
  private lastVector?:XY;
  private settlePosition=0;

  private realPose?: {angle:number;t:number};
  private settlePose=0;
  private shadowAngle = -Math.PI/3;
  private hideTimer?: ReturnType<typeof setTimeout>;
  private rendered = 0;
  private predicted: Point[] = [];
  private lastPreview?: Box;
  private pendingInk?: Box;
  private maskPixels?: Box;
  private predictionExpiry = -Infinity;
  private predictionTimer?:ReturnType<typeof setTimeout>;
  private mask = surface();
  private scratch = surface();
  private waiting=false;
  private pencilPreview:PencilPreview;
  private immediatePencil=false;
  private pencilFrame=0;
  private retained?:{camera:Camera;revision:number;surface:HTMLCanvasElement};
  private warmTimer?:ReturnType<typeof setTimeout>;
  private cancelWarm(){
    clearTimeout(this.warmTimer);
    if(this.warmIdle!==undefined)cancelIdleCallback(this.warmIdle);
    this.warmIdle=undefined;
  }
  private warmIdle?:number;
  private navigated=false;
  private viewVersion=0;
  private submitted?:{ink?:Stroke;camera:Camera;ratio:number;area:Box;sequence:number;pencil?:ReturnType<typeof takePencil>;presented?:()=>void};
  private nextPresentation?:()=>void;
  private gpu?:Awaited<ReturnType<typeof openPaper>>;
  private touches = new Map<number,XY>();
  private gesture?: {pos:XY; distance:number; camera:Camera};

  private full = true;
  private pacing=new FramePacing();
  private recovery?:ReturnType<typeof setTimeout>;
  private retriedGPU=false;
  private recoveryDue=false;
  private get cadence(){return this.pacing.period;}
  private get paperBlocked(){
    return !!this.gpu && (this.gpu.busy || this.gpu.pending>=paperQueueLimit && !!this.active && !this.localPencil());
  }
  private navigating = false;
  private interactiveNavigation = false;
  private navigationPaper=new NavigationPaper();
  private cancelCameraFrame?:()=>void;
  private navigationTimer?:ReturnType<typeof setTimeout>;
  private sizeDirty = true;
  private rect: DOMRect;
  private observer: ResizeObserver;
  private events = new AbortController();
  readonly=false;
  fingerWriting=false;
  constructor(private canvas: HTMLCanvasElement, private cursor: HTMLElement,
    private settings: ()=>Settings|null, private commit: (s:Stroke)=>void, private moved: (c:Camera,moving?:boolean)=>void, private editAt:(pos:XY)=>void,
    private assist?:{cue:(cue:InkCue|null)=>void;open:(cue:InkCue,mark?:Stroke)=>void},
    embedded=false) {
    this.pencilPreview=new PencilPreview(canvas);
    this.rect=canvas.getBoundingClientRect();
    this.shadow=cursor.querySelector('.barrel-shadow')!; this.tipElement=cursor.querySelector('.tip-outline')!;
    const opts = { signal:this.events.signal };
    const surface=canvas.parentElement!;
    this.navigationPaper.mount(surface);
    const grid=surface.querySelector('.paper-grid');
    const paper=(target:EventTarget|null)=>target===canvas || target===grid;
    const chat=(target:EventTarget|null):target is Element=>target instanceof Element && !!target.closest('.assistant-frame');
    const writable=(target:EventTarget|null)=>chat(target) && !target.closest('button,a,input,textarea,select,.intelligent,[contenteditable=true]');
    // Native controls and the lasso own one finger. Share the two-finger
    // recognizer with the paper, even when contacts start on different layers.
    const overlay=(target:EventTarget|null)=>target instanceof Element && !target.closest('.lasso-actions') && target.closest<HTMLElement>('.board-media,.lasso-stage');
    const ink=(e:PointerEvent)=>paper(e.target) || (e.pointerType==='pen' && writable(e.target));
    surface.addEventListener('pointerdown',e=>{
      if(ink(e) || (e.button===1 && chat(e.target))){
        if(embedded)this.rect=canvas.getBoundingClientRect();
        this.down(e);
      }else{
        const layer=overlay(e.target);
        if(layer)this.down(e,layer);
      }
    },{...opts,capture:true});
    surface.addEventListener('pointermove',e=>{
      if(this.tap?.id===e.pointerId){
        const p=this.local(e);
        if(Math.hypot(p.x-this.tap.pos.x,p.y-this.tap.pos.y)>5)this.tap=undefined;
      }
      if(ink(e) || (e.pointerType==='touch' && overlay(e.target)))this.move(e);
    },{...opts,capture:true});
    // Capture may be rejected or lost on rapid Pencil lifts. Terminals can target another element.
    window.addEventListener('pointerup',this.up,{...opts,capture:true});
    window.addEventListener('pointercancel',this.cancel,{...opts,capture:true});
    surface.addEventListener('pointerover',e=>{
      if(ink(e) && !this.active && this.canHover(e)){
        if(embedded)this.rect=canvas.getBoundingClientRect();
        this.pointerPreview(e,false);
      }
    },opts);
    surface.addEventListener('pointerrawupdate',event=>{
      const e=event as PointerEvent;
      if(e.pointerType==='pen' && ink(e) && !this.gesture)this.pointerPreview(e,!!this.active);
    },{...opts,capture:true});
    surface.addEventListener('pointerout',e=>{if(ink(e) && this.canHover(e) && !this.active)this.hide();},opts);
    for(const type of ['touchstart','touchmove','touchend','touchcancel'] as const)
      surface.addEventListener(type,e=>{
        if(overlay(e.target) || paper(e.target)){
          if(embedded && type==='touchstart')this.rect=canvas.getBoundingClientRect();
          if(paper(e.target))this.stylusTouch(e);
          const hands=Array.from(e.touches??e.targetTouches??[]).filter(t=>
            (t as Touch & {touchType?:string}).touchType!=='stylus' && (!t.target || paper(t.target) || overlay(t.target)));
          this.fingers(e,hands,hands.length===1 && !!overlay(hands[0].target));
        }else if(writable(e.target) && Array.from(e.changedTouches).some(t=>(t as Touch & {touchType?:string}).touchType==='stylus')){
          if(embedded && type==='touchstart')this.rect=canvas.getBoundingClientRect();
          this.stylusTouch(e);
        }
      },{...opts,passive:false,capture:true});
    surface.addEventListener('gesturestart',e=>{if(paper(e.target) || overlay(e.target))e.preventDefault();},{...opts,passive:false});
    surface.addEventListener('wheel',e=>{
      if(paper(e.target)){
        if(embedded && !e.ctrlKey && !e.metaKey)return;
        if(embedded)this.rect=canvas.getBoundingClientRect();
        this.wheel(e);return;
      }
      if(!chat(e.target))return;
      if(!e.ctrlKey && !e.metaKey){
        // Check the entire scroll chain. A chart or table may be inside a longer answer.
        for(let node:HTMLElement|null=e.target instanceof HTMLElement?e.target:e.target.parentElement;node && !node.classList.contains('assistant-frame');node=node.parentElement){
          if(!node.matches('.body,textarea,.intelligent,.table-scroll'))continue;
          if((e.deltaY>0 && node.scrollTop+node.clientHeight<node.scrollHeight-1) || (e.deltaY<0 && node.scrollTop>0) ||
            (e.deltaX>0 && node.scrollLeft+node.clientWidth<node.scrollWidth-1) || (e.deltaX<0 && node.scrollLeft>0))return;
        }
      }
      this.wheel(e);
    },{...opts,passive:false});
    window.addEventListener('blur',()=>this.interrupt(),opts);
    document.addEventListener('visibilitychange',()=>{
      if(document.hidden)this.interrupt();
      else this.recoverPaperIfIdle();
    },opts);
    this.observer = new ResizeObserver(()=>{this.rect=canvas.getBoundingClientRect();this.sizeDirty=true;this.schedule();}); this.observer.observe(canvas);
    canvas.dataset.renderer=navigator.gpu?'initializing':'canvas2d';
    if(navigator.gpu)this.connectPaper();
    this.schedule();
  }
  private connectPaper() {
    let lost=false,installed=false;
    void import('./render/paper-display').then(({openPaper})=>openPaper(this.scene,()=>this.viewVersion,()=>{
      lost=true;
      if(installed)this.fallback();
    },(elapsed,cpuMs,current)=>{
      const now=performance.now();
      this.pacing.feedback(now,cpuMs,{pending:this.gpu?.pending??0},!!this.active || this.navigating,elapsed);
      this.pacing.update('paper-worker',cpuMs);
      if(detailedRendering)window.dispatchEvent(new CustomEvent('write-paper-worker',{detail:{roundTripMs:elapsed,cpuMs}}));
      const frame=this.submitted;
      if(current && frame && this.gpu && !this.interactiveNavigation){
        this.showPaper(this.gpu.name);
        if(!this.pendingInk && !this.full)this.retainPaper();
        this.clearNavigationPaper();
        this.pencilPreview.presented(frame.sequence,this.camera,this.ratio,()=>this.predicted,true);
        paperPainted(this.gpu.canvas,frame.camera,frame.area,frame.ratio,this.pencilPreview,!!this.active);
        if(frame.ink && frame.ink===this.active)writingDelivered();
        pencilDelivered(frame.pencil);
        this.presented(frame.presented);
      }
      this.submitted=undefined;
      this.resumePaper();
    },timing=>{
      this.pacing.feedback(performance.now(),0,timing,!!this.active || this.navigating);
      if(detailedRendering)window.dispatchEvent(new CustomEvent('write-gpu-metrics',{detail:{layer:'paper',...timing}}));
      this.resumePaper();
    })).then(gpu=>{
      if(this.events.signal.aborted){gpu.close();return;}
      if(lost){gpu.close();this.canvas.dataset.renderer='canvas2d';return;}
      this.gpu=gpu;installed=true;
      this.mask.width=this.mask.height=1;this.maskPixels=undefined;
      gpu.canvas.className='gpu-paper';gpu.canvas.setAttribute('aria-hidden','true');this.canvas.before(gpu.canvas);
      this.full=true;this.rendered=0;this.schedule();
    }).catch(()=>{this.canvas.dataset.renderer='canvas2d';});
  }
  private showPaper(name:'webgpu'|'webgpu-worker'){
    if(this.canvas.dataset.renderer===name)return;
    this.canvas.getContext('2d')?.clearRect(0,0,this.canvas.width,this.canvas.height);
    this.canvas.dataset.renderer=name;
  }
  private resumePaper(){
    if(!this.waiting || this.paperBlocked)return;
    this.waiting=false;
    this.schedule(true);
  }
  private recoverPaperIfIdle(){
    if(!this.recoveryDue || this.active || this.navigating || document.hidden || this.events.signal.aborted)return;
    this.recoveryDue=false;
    this.connectPaper();
  }
  private fallback() {
    this.pencilPreview.reset();
    this.gpu?.close();this.gpu=undefined;
    this.submitted=undefined;this.waiting=false;
    this.canvas.dataset.renderer='canvas2d';
    this.mask.width=this.canvas.width;this.mask.height=this.canvas.height;this.maskPixels=undefined;
    this.full=true;this.rendered=0;
    if(this.events.signal.aborted)return;
    this.schedule();
    if(!this.retriedGPU){
      this.retriedGPU=true;
      this.recovery=setTimeout(()=>{
        this.recovery=undefined;
        this.recoveryDue=true;
        this.recoverPaperIfIdle();
      },1200);
    }
  }
  dispose() { this.cancelWarm(); cancelAnimationFrame(this.pencilFrame);clearTimeout(this.recovery);this.pacing.close();clearTimeout(this.navigationTimer);this.cancelCameraFrame?.();releaseGlass(this.navigationPaper);this.navigationPaper.close();this.canvas.parentElement?.removeAttribute('data-navigating');this.pencilPreview.dispose();clearTimeout(this.predictionTimer);this.gpu?.close();clearTimeout(this.aiTimer);clearTimeout(this.holdTimer);cancelAnimationFrame(this.settlePose);cancelAnimationFrame(this.settlePosition);clearTimeout(this.hideTimer); this.events.abort(); this.observer.disconnect(); cancelAnimationFrame(this.frame); }
  private resize() {
    this.rect=this.canvas.getBoundingClientRect();
    const width=Math.max(1,this.rect.width), height=Math.max(1,this.rect.height);
    // On a Retina display, oversampling multiplies both the mask and the
    // paper's pixel traffic. Keep native pixels, and supersample low-DPI ink.
    const dpr=window.devicePixelRatio || 1;
    const density=Math.max(dpr,Math.min(2,dpr*1.5));
    const ratio=Math.min(density,4,4096/Math.max(width,height),Math.sqrt(9*1024*1024/(width*height)));
    const w=Math.max(1,Math.round(width*ratio)), h=Math.max(1,Math.round(height*ratio));
    if(this.canvas.width===w && this.canvas.height===h && ratio===this.ratio) return;
    this.pencilPreview.reset();
    this.retained=undefined;
    this.viewVersion++;
    this.ratio=ratio;
    this.canvas.width=w;this.canvas.height=h;
    if(!this.gpu){this.mask.width=w;this.mask.height=h;}
    this.rendered=0; this.lastPreview=undefined; this.maskPixels=undefined;
    this.full=true;
  }
  private clearNavigationPaper(){
    this.navigationPaper.hide();this.navigated=false;
  }
  private paintNavigation(){
    const paper=this.navigationPaper;
    const start=performance.now();
    this.pacing.wake();
    this.moved({...this.camera},true);
    this.navigated=true;
    const mapping=paper.present(this.scene,this.camera,Math.max(1,this.rect.width),Math.max(1,this.rect.height),this.pacing.quality);
    const host=this.canvas.parentElement;
    if(host && !host.hasAttribute('data-navigating'))host.setAttribute('data-navigating','');
    prepareGlass(paper);
    navigationPainted(this.camera,mapping);
    navigationDelivered();
    const elapsed=performance.now()-start;
    this.pacing.navigation(start,elapsed,this.gpu?.pending??0);
    this.pacing.update('navigation',elapsed);
  }
  private settleNavigation(){
    clearTimeout(this.navigationTimer);
    if(this.cancelCameraFrame){this.cancelCameraFrame();this.cancelCameraFrame=undefined;this.paintNavigation();}
    this.interactiveNavigation=this.navigating=false;
    resetNavigationFps();
    this.moved({...this.camera});
    this.pacing.settle();
    // changed() already invalidated the view. A non-interactive jump may
    // have rendered the final camera before this inactivity timer elapsed.
    if(this.full || this.pendingInk)this.schedule();
  }
  afterNextPaint(callback:()=>void){
    this.nextPresentation=callback;
  }
  private presented(callback?:()=>void){
    if(!callback || this.nextPresentation!==callback)return;
    this.nextPresentation=undefined;
    callback();
  }
  changed(interactive=false) {
    this.cancelWarm();
    this.viewVersion++;
    const starting=interactive && !this.interactiveNavigation;
    if(!interactive)this.navigated=false;
    if(!interactive || starting)this.pencilPreview.reset();
    this.navigating=true;
    this.interactiveNavigation=interactive;
    clearTimeout(this.navigationTimer);
    if(!interactive || !this.touches.size)this.navigationTimer=setTimeout(()=>this.settleNavigation(),250);
    this.full=true;
    this.rendered=0;
    if(!interactive)this.moved({...this.camera});
    if(starting){
      // Reveal the first move immediately. Later samples share the browser frame.
      cancelAnimationFrame(this.frame);this.frame=0;
      this.paintNavigation();
    }else{
      this.schedule(true);
    }
  }
  setStroke(stroke:Item,visible:boolean) {
    const area=this.scene.set(stroke,visible);
    if(!area)return;
    this.navigationPaper.invalidate(area);this.pendingInk=union(this.pendingInk,area);this.schedule();
    if(!visible || stroke.tool!=='text')return;
    void prepareMath([stroke])?.then(()=>{
      if(this.events.signal.aborted || this.scene.get(stroke.id)!==stroke)return;
      // Editing commits synchronously. Reindex the same object once its final formula bounds are known.
      this.setStroke(stroke,false);this.setStroke(stroke,true);
    }).catch(()=>{});
  }
  hide() { cancelAnimationFrame(this.settlePosition);this.lastPosition=this.lastVector=undefined;cancelAnimationFrame(this.settlePose);this.realPose=undefined;clearTimeout(this.hideTimer); this.cursor.hidden = true; }
  private localPencil(){
    return this.immediatePencil && !!this.gpu &&
      this.active?.tool==='pencil' && !this.active.shape && !this.aiCue && !this.consumed;
  }
  private schedule(input=false) {
    this.recoverPaperIfIdle();
    this.pacing.wake();
    if(this.interactiveNavigation){
      cancelAnimationFrame(this.frame);this.frame=0;
      this.cancelCameraFrame??=cameraFrame(()=>{
        this.cancelCameraFrame=undefined;
        if(this.interactiveNavigation)this.paintNavigation();
      });
      return;
    }
    if(this.localPencil()){
      // First contact paints synchronously. Keep all coalesced samples, but
      // only rasterize the revisable tip once for the next display frame.
      if(input && this.active!.points.length>1){
        this.pencilFrame ||= requestAnimationFrame(()=>{
          this.pencilFrame=0;
          if(this.localPencil())this.schedule();
        });
        return;
      }
      if(this.sizeDirty){this.resize();this.sizeDirty=false;}
      const start=detailedRendering?performance.now():0;
      const area=this.pencilPreview.draw(this.active!,this.predicted,this.camera,this.ratio);
      if(area){
        writingDelivered();
        pencilDelivered(takePencil(this.canvas,this.active!.id));
        paperPainted(this.gpu!.canvas,this.camera,area,this.ratio,this.pencilPreview,true);
        this.pacing.update('ink',start?performance.now()-start:0);
      }
      if(this.predicted.length && this.predictionTimer===undefined)this.expirePrediction();
      if(!this.full && !this.pendingInk)return;
    }
    if(this.paperBlocked){this.waiting=true;return;}
    const now=performance.now();
    // The fallback canvas can place the first dot before the next animation
    // callback too. Never pull a pending full-paper repaint into a pen event.
    const firstDot=!this.gpu && !this.full && !this.sizeDirty && !this.pendingInk &&
      this.active?.tool==='pencil' && this.active.points.length===1 && !this.rendered;
    if(input && !document.hidden && (firstDot || this.gpu?.name==='webgpu-worker' && this.pacing.early(now))){
      cancelAnimationFrame(this.frame);this.frame=0;this.renderQueued(now);return;
    }
    if(!this.frame)this.frame=requestAnimationFrame(stamp=>{
      this.frame=0;this.renderQueued(stamp);
    });
  }
  private retainPaper(){
    if(this.active || this.aiCue || this.full || this.pendingInk)return;
    const surface=this.gpu?.canvas??this.canvas;
    this.retained={camera:{...this.camera},revision:this.scene.revision,surface};
    this.cancelWarm();
    if(!this.scene.entries.size || powerSaving)return;
    const version=this.viewVersion;
    this.warmTimer=setTimeout(()=>{
      if(this.active || this.navigating || version!==this.viewVersion || document.hidden || this.events.signal.aborted)return;
      const dpr=this.navigationPaper.densityForZoomOut();
      const tiles=this.scene.warmTiles(this.camera,dpr,this.rect.width,this.rect.height);
      const warm=()=>{
        if(this.active || this.navigating || version!==this.viewVersion || document.hidden || this.events.signal.aborted)return;
        const tile=tiles.shift();
        if(!tile)return;
        if(this.gpu?.warm){
          if(!this.gpu.warm(tile))return;
        }else{
          // Leave the input thread alone when the platform cannot signal
          // spare time. Unprepared tiles are still generated on demand.
          if(typeof requestIdleCallback!=='function')return;
          this.warmIdle=requestIdleCallback(deadline=>{
            this.warmIdle=undefined;
            if(deadline.timeRemaining()>6 && !this.active && version===this.viewVersion)
              this.scene.tile(tile.x,tile.y,tile.scale);
            if(tiles.length)this.warmTimer=setTimeout(warm,32);
          });
          return;
        }
        if(tiles.length)this.warmTimer=setTimeout(warm,32);
      };
      warm();
    },300);
  }
  // At equal zoom the overlap is already in the retained surface. Reuse
  // exact integer pixels, then paint only the newly exposed strips.
  private panRetained():Box|undefined{
    const old=this.retained;
    if(!old || this.active || !this.full || this.pendingInk || this.aiCue ||
      this.scene.revision!==old.revision || old.camera.zoom!==this.camera.zoom ||
      old.surface!==(this.gpu?.canvas??this.canvas))return;
    const k=this.camera.zoom*this.ratio;
    const sx=(old.camera.x-this.camera.x)*k,sy=(old.camera.y-this.camera.y)*k;
    const dx=Math.round(sx),dy=Math.round(sy);
    const {width:w,height:h}=old.surface;
    if(Math.abs(dx-sx)>.00001 || Math.abs(dy-sy)>.00001 ||
      Math.abs(dx)>=w*.6 || Math.abs(dy)>=h*.6)return;
    if(!dx && !dy){this.full=false;return {x:0,y:0,right:w,bottom:h};}
    const ctx=old.surface.getContext('2d')!;
    const x=Math.max(0,dx),y=Math.max(0,dy),right=Math.min(w,w+dx),bottom=Math.min(h,h+dy);
    ctx.save();ctx.globalCompositeOperation='copy';
    ctx.drawImage(old.surface,dx,dy);ctx.restore();
    const paint=(area:Box)=>this.scene.paint(ctx,this.camera,this.ratio,area,this.gpu?'low':'high');
    if(dx)paint({x:dx>0?0:right,y:0,right:dx>0?x:w,bottom:h});
    if(dy)paint({x,y:dy>0?0:bottom,right,bottom:dy>0?y:h});
    this.full=false;
    return {x:0,y:0,right:w,bottom:h};
  }
  private renderQueued(now:number){
    if(this.interactiveNavigation){this.paintNavigation();return;}
    if(this.paperBlocked){this.waiting=true;return;}
    const start=performance.now();
    const resizing=this.sizeDirty;
    if(resizing){this.resize();this.sizeDirty=false;}
    // The visible navigation layer already covers the final viewport.
    // Do not rasterize a second high-resolution grid before submitting it.
    if(!this.active && (!this.navigationPaper.active || this.pendingInk || resizing || !this.navigated || this.navigationPaper.needsRefinement(this.camera))){
      this.navigationPaper.prepare(this.scene,this.camera,Math.max(1,this.rect.width),Math.max(1,this.rect.height));
      warmGlass(this.navigationPaper);
    }
    if(this.predicted.length && performance.now()>=this.predictionExpiry)this.predicted=[];
    const presented=this.nextPresentation;
    const pencil=takePencil(this.canvas);
    let area:Box|undefined;
    try { area=this.panRetained()??this.paint(); }
    catch(error){if(!this.gpu)throw error;this.fallback();area=this.paint();}
    if(area){
      metric('cpuMs',performance.now()-start);
      this.pacing.submitted(now);
      if(this.gpu?.busy)this.submitted={ink:this.localPencil()?undefined:this.active,camera:{...this.camera},ratio:this.ratio,area,sequence:this.pencilPreview.sequence,presented,pencil};
      else{
        this.retainPaper();
        this.clearNavigationPaper();
        this.pacing.update(this.active?'ink':'paper-main',performance.now()-start);
        if(this.gpu){
          this.showPaper(this.gpu.name);
          this.pencilPreview.presented(this.pencilPreview.sequence,this.camera,this.ratio,()=>this.predicted,true);
        }
        paperPainted(this.gpu?.canvas ?? this.canvas,this.camera,area,this.ratio,this.gpu?this.pencilPreview:undefined,!!this.active);
        if(this.active && !this.localPencil())writingDelivered();
        pencilDelivered(pencil);
        this.presented(presented);
      }
    }
    if(this.predicted.length && this.predictionTimer===undefined)this.expirePrediction();
    else if(!this.predicted.length){clearTimeout(this.predictionTimer);this.predictionTimer=undefined;}
    if(area)this.pacing.feedback(now,performance.now()-start,{pending:this.gpu?.pending??0},!!this.active || this.navigating);
  }
  // A stationary forecast only needs one redraw, when it expires or a real sample replaces it.
  private expirePrediction=()=>{
    this.predictionTimer=undefined;
    if(!this.predicted.length)return;
    const remaining=this.predictionExpiry-performance.now();
    if(remaining>0){this.predictionTimer=setTimeout(this.expirePrediction,Math.ceil(remaining));return;}
    this.predicted=[];this.schedule();
  };
  private local(e: {clientX:number; clientY:number}): XY {
    return {x:e.clientX-this.rect.left,y:e.clientY-this.rect.top};
  }
  private sample(e: PointerEvent, pos:XY, lastPressure?: number): Point {
    if(e.pointerType==='touch')return this.fingerPoint(pos,e.timeStamp);
    let alt = e.altitudeAngle, az = e.azimuthAngle;
    if (!Number.isFinite(alt) || !Number.isFinite(az) || (alt === Math.PI/2 && (e.tiltX || e.tiltY))) {
      const tx = Math.tan(e.tiltX*Math.PI/180), ty = Math.tan(e.tiltY*Math.PI/180);
      alt = Math.atan2(1,Math.hypot(tx,ty)); az = Math.atan2(ty,tx);
    }
    return { x:this.camera.x+pos.x/this.camera.zoom, y:this.camera.y+pos.y/this.camera.zoom, t:e.timeStamp,
      p:clamp(lastPressure ?? e.pressure,0,1),
      alt:clamp(alt,0,Math.PI/2), az, roll:clamp(e.twist || 0,0,359)*Math.PI/180 };
  }
  private fingerPoint(pos:XY,t:number):Point {
    return {x:this.camera.x+pos.x/this.camera.zoom,y:this.camera.y+pos.y/this.camera.zoom,t,p:.5,alt:Math.PI/2,az:0,roll:0};
  }
  private placeCursor(pos:XY,time:number) {
    if(time<this.positionTime)return;
    const prev=this.lastPosition, dt=time-this.positionTime, v=this.lastVector;
    if(dt===0 && prev?.x===pos.x && prev.y===pos.y)return;
    this.positionTime=time;this.lastPosition=pos;
    const draw=(x:number,y:number)=>{this.cursor.style.transform='translate3d('+x+'px,'+y+'px,0)';};
    cancelAnimationFrame(this.settlePosition);
    if(prev){
      const dx=pos.x-prev.x,dy=pos.y-prev.y,d=Math.hypot(dx,dy);
      this.lastVector={x:dx,y:dy};
      // Compensate only steady travel; turns, pauses and contact boundaries return to measured coordinates.
      if(v && d>.2 && dt>=2 && dt<=24 && dx*v.x+dy*v.y>.9*d*Math.hypot(v.x,v.y)){
        const lead=Math.min(4/d,Math.min(5,this.cadence/2)/dt);
        draw(pos.x+dx*lead,pos.y+dy*lead);
        this.settlePosition=requestAnimationFrame(()=>{this.settlePosition=requestAnimationFrame(()=>draw(pos.x,pos.y));});
        return;
      }
    }
    draw(pos.x,pos.y);
  }
  private preview(p:Point, pos:XY, contact:boolean, positionTime=p.t, reliablePose=true) {
    if(this.aiCue || this.consumed || this.gesture || (positionTime<this.positionTime && p.t<=this.poseTime))return;
    const s=this.settings();if(!s){this.hide();return;}
    clearTimeout(this.hideTimer);
    this.cursor.hidden=false;
    if(this.cursor.dataset.tool!==s.tool)this.cursor.dataset.tool=s.tool;
    const state=String(contact);
    if(this.cursor.dataset.contact!==state)this.cursor.dataset.contact=state;
    this.placeCursor(pos,positionTime);
    if(p.t<this.poseTime || !reliablePose)return;
    this.poseTime=p.t;
    const n=nib(p,s);
    this.tipElement.style.width=Math.max(3,n.a*2*this.camera.zoom)+'px';
    this.tipElement.style.height=Math.max(3,n.b*2*this.camera.zoom)+'px';
    this.tipElement.style.transform='translate(-50%,-50%) rotate('+n.angle+'rad)';
    if(p.alt<Math.PI/2 || p.az!==0)this.shadowAngle=p.az;
    const angle=this.shadowAngle, scale=(36+72*Math.cos(p.alt))/100;
    const draw=(az:number)=>{this.shadow.style.transform='rotate('+az+'rad) scaleX('+scale+')';};
    const prev=this.realPose;
    this.realPose={angle,t:p.t};
    cancelAnimationFrame(this.settlePose);
    const dt=prev ? p.t-prev.t : 0;
    if(prev && dt>=2 && dt<=24){
      const delta=Math.atan2(Math.sin(angle-prev.angle),Math.cos(angle-prev.angle));
      const lead=clamp(delta/dt*Math.min(6,this.cadence/2),-.12,.12);
      if(Math.abs(delta)<.5 && Math.abs(lead)>.003){
        draw(angle+lead);
        this.settlePose=requestAnimationFrame(()=>{this.settlePose=requestAnimationFrame(()=>draw(angle));});return;
      }
    }
    draw(angle);
  }
  private canHover(e:PointerEvent) {
    // Some iPad hover packets have mouse semantics, even with a Pencil nearby.
    return e.pointerType==='pen' || e.pointerType==='mouse';
  }
  private pointerPreview(e:PointerEvent,contact:boolean,samples=e.getCoalescedEvents?.() ?? []) {
    const neutral=(v:PointerEvent)=>!v.tiltX && !v.tiltY && !v.azimuthAngle && (v.altitudeAngle===undefined || v.altitudeAngle===Math.PI/2);
    let newest=e, pose:PointerEvent|undefined=neutral(e)?undefined:e;
    for(const sample of samples){
      if(sample.timeStamp>=newest.timeStamp)newest=sample;
      if(!neutral(sample) && (!pose || sample.timeStamp>=pose.timeStamp))pose=sample;
    }
    this.cursor.dataset.device=e.pointerType;
    const pos=this.local(newest), p=this.sample(pose ?? newest,pos,contact ? undefined : 0.5);
    this.preview(p,pos,contact,newest.timeStamp,!!pose || !this.realPose || newest.pointerType==='pen' && newest.altitudeAngle===Math.PI/2 && newest.pressure>0);
  }
  private capture(id:number) {
    try {this.canvas.setPointerCapture(id);}
    catch(error) {if(!(error instanceof DOMException && error.name==='NotFoundError'))throw error;}
  }
  private recentAt(p:XY){
    const r=this.recent;
    if(!r || performance.now()-r.at>=8000 || !this.scene.get(r.stroke.id))return;
    const k=inkKnot(r.stroke,this.camera.zoom);
    if(k && Math.hypot(k.x-p.x,k.y-p.y)<=k.radius+6/this.camera.zoom)return r.stroke;
  }
  private begin(p:Point, pos:XY, pointer?:number, finger?:{nativeId?:number},trustedPenTime?:number) {
    const settings=this.settings();if(!settings)return;
    if(this.interactiveNavigation)this.settleNavigation();
    this.finish(!this.finger);this.cancelCue();this.consumed=false;
    if(!finger){
      if(this.nativeHands)for(const id of this.touches.keys())this.ignoredHands.add(id);
      this.touches.clear();
    }
    this.finishPinch(false);this.finger=finger;this.gesture=undefined;
    this.pointer=pointer; this.positionTime=this.poseTime=-Infinity;this.realPose=undefined;this.lastPosition=this.lastVector=undefined;
    clearTimeout(this.navigationTimer);
    this.navigating=false;
    this.immediatePencil=settings.tool==='pencil' && this.canvas.dataset.renderer?.startsWith('webgpu')===true;
    this.cancelWarm();this.retained=undefined;
    this.active={...settings,id:newId(),points:[p]};
    pencilStarted(this.canvas,this.active.id,trustedPenTime);
    if(this.active.tool==='pencil') this.active.stabilizeZoom=this.camera.zoom;
    this.rendered=0; this.lastPreview=undefined; this.predicted=[];
    this.pressedMark=undefined;
    if(this.assist && settings.tool!=='eraser'){
      this.pressedMark=this.recentAt(p);
      if(this.pressedMark)this.armAssistant(p.p);
    }
    this.recent=undefined;
    this.holdAnchor=p; this.preview(p,pos,true); this.schedule(true);
  }
  private sameStart(p:Point) {
    const first=this.active?.points[0];
    return first && Math.abs(first.t-p.t)<50 &&
      Math.hypot(first.x-p.x,first.y-p.y)*this.camera.zoom<7;
  }
  private down = (e:PointerEvent,layer?:HTMLElement) => {
    if(((e.pointerType==='mouse' && e.button===1) || (this.readonly && e.pointerType!=='touch' && e.button===0)) && !this.active){
      e.preventDefault();this.tap=undefined;this.panMouse=e.pointerId;this.capture(e.pointerId);
      this.touches.set(e.pointerId,this.local(e));this.startGesture();return;
    }
    const settings=layer?null:this.settings();
    if(e.pointerType==='touch' && ((this.active && !this.finger) || this.palm(e.width,e.height)))return;
    this.tap=e.isPrimary!==false && e.button===0 && !this.touches.size && (!settings || this.onFileTap)
      ? {id:e.pointerId,pos:this.local(e),time:e.timeStamp,edit:!layer && !settings,file:layer?.dataset.file} : undefined;
    if(!settings && e.pointerType!=='touch')return;
    if (e.pointerType==='touch') {
      const pos=this.local(e);
      this.handPointers.set(e.pointerId,{pos,time:e.timeStamp});
      if(this.nativeHands){
        for(const [id,at] of this.touches)this.pairHand(id,at);
        return;
      }
      if(this.touches.size>=2)return;
      const draw=this.fingerWriting && settings && !this.touches.size;
      this.touches.set(e.pointerId,pos);
      if(layer && this.touches.size===1)return;
      if(!layer)this.capture(e.pointerId);
      if(draw){
        this.cursor.dataset.device='touch';
        this.begin(this.fingerPoint(pos,e.timeStamp),pos,e.pointerId,{});
        this.pointerSampleTime=e.timeStamp;
      }else{
        if(this.finger)this.finish(false);
        this.startGesture();
      }
      return;
    }
    if ((e.pointerType!=='pen' && e.pointerType!=='mouse') || (e.button!==0 && e.button!==-1) || (e.pointerType==='mouse' && this.active)) return;
    this.cursor.dataset.device=e.pointerType;
    const pos=this.local(e), p=this.sample(e,pos);
    if(this.penTouch!==undefined && this.pointer===undefined && this.sameStart(p)) this.pointer=e.pointerId;
    else this.begin(p,pos,e.pointerId,undefined,e.isTrusted && e.pointerType==='pen'?e.timeStamp:undefined);
    this.pointerSampleTime=e.timeStamp;
    this.capture(e.pointerId);
  };
  // WebKit can supply a stylus Touch even when the corresponding Pointer sequence is incomplete.
  private stylusTouch = (event:TouchEvent) => {
    type PencilTouch = Touch & {touchType?:string; force?:number; altitudeAngle?:number; azimuthAngle?:number};
    for(const touch of Array.from(event.changedTouches) as PencilTouch[]) {
      if(touch.touchType!=='stylus' || !this.settings())continue;
      this.cursor.dataset.device='pen';
      if(event.cancelable)event.preventDefault();
      const pos=this.local(touch), last=this.active?.points.at(-1);
      const p:Point={x:this.camera.x+pos.x/this.camera.zoom,y:this.camera.y+pos.y/this.camera.zoom,t:event.timeStamp,
        p:clamp(touch.force ?? 0.5,0,1),alt:clamp(touch.altitudeAngle ?? Math.PI/2,0,Math.PI/2),
        az:touch.azimuthAngle ?? 0,roll:last?.roll ?? 0};
      if(event.type==='touchstart') {
        const paired=!this.finger && this.pointer!==undefined && this.penTouch===undefined && this.sameStart(p);
        if(!paired) this.begin({...p,roll:0},pos,undefined,undefined,event.isTrusted?event.timeStamp:undefined);
        this.penTouch=touch.identifier;
      } else if(this.active && this.penTouch===touch.identifier && p.t>=this.active.points[0].t) {
        if(event.type==='touchmove') {
          // A fresh native pose can arrive between two Pointer Events with identical coordinates.
          if(Number.isFinite(touch.azimuthAngle))this.preview(p,pos,true);
          if(this.pointer!==undefined && p.t-this.pointerSampleTime<32)continue;
          this.active.points.push(p);this.trackHold(p);this.predicted=[];this.schedule(true);
        } else {
          if(event.type==='touchend' && last && (p.x!==last.x || p.y!==last.y))
            this.active.points.push({...p,p:p.p || last.p});
          if(event.type==='touchend')this.adjustHeld(p);
          if(event.type==='touchend' && this.tap?.id===this.pointer)this.resolveTap(pos,p.t);
          this.lastEnd=p.t;this.finish();
        }
      }
    }
  };
  private pairHand(id:number,pos:XY){
    let match:HandPointer|undefined,nearest=2;
    for(const hand of this.handPointers.values()){
      if(hand.nativeId===id)return hand;
      if(hand.nativeId!==undefined)continue;
      const distance=Math.hypot(hand.pos.x-pos.x,hand.pos.y-pos.y);
      if(distance<nearest){nearest=distance;match=hand;}
    }
    if(match)match.nativeId=id;
    return match;
  }
  private fingers(event:TouchEvent,hands:Touch[],passThrough:boolean) {
    if(!hands.length && !this.nativeHands)return;
    if(event.cancelable && !passThrough && (hands.length || this.gesture || this.finger))event.preventDefault();
    const mayBegin=!this.nativeHands && !this.gesture && event.type==='touchstart';
    if(!this.nativeHands){this.touches.clear();this.gesture=undefined;}
    this.nativeHands=hands.length>0;
    if(hands.length>1)this.tap=undefined;
    const down=new Set(hands.map(t=>t.identifier));
    for(const id of this.ignoredHands)if(!down.has(id))this.ignoredHands.delete(id);
    const contacts=new Map<number,XY>();
    for(const t of hands){
      if((this.active && !this.finger) || this.palm(2*t.radiusX,2*t.radiusY))this.ignoredHands.add(t.identifier);
      if(contacts.size>=2 || this.ignoredHands.has(t.identifier))continue;
      const pos=this.local(t),hand=this.pairHand(t.identifier,pos);
      if(hand && hand.time<=event.timeStamp){hand.pos=pos;hand.time=event.timeStamp;}
      contacts.set(t.identifier,hand?.pos??pos);
    }
    const changed=contacts.size!==this.touches.size || [...contacts.keys()].some(id=>!this.touches.has(id));
    // Finish the old gesture with its latest samples before rebasing the new
    // one, including motion reported only as a finger lands or lifts.
    if(changed && this.gesture && event.type!=='touchcancel'){
      for(const [id,pos] of contacts)if(this.touches.has(id))this.touches.set(id,pos);
      if(event.type==='touchend')for(const t of Array.from(event.changedTouches)){
        if(this.touches.has(t.identifier))this.touches.set(t.identifier,this.local(t));
      }
      this.updateGesture();
    }
    if(event.type==='touchend' || event.type==='touchcancel')for(const [id,hand] of this.handPointers){
      if(hand.nativeId!==undefined && !down.has(hand.nativeId))this.handPointers.delete(id);
    }
    if(event.type==='touchcancel')this.finishPinch(false);
    this.touches=contacts;
    // Two fingers take over navigation before the provisional first stroke reaches history.
    if(this.finger && contacts.size>1)this.finish(false);
    if(passThrough){
      this.finishPinch(event.type!=='touchcancel');this.gesture=undefined;this.swipe=undefined;
      return;
    }
    if(this.finger){
      this.finger.nativeId??=contacts.keys().next().value;
      const sample=Array.from(event.changedTouches).find(t=>t.identifier===this.finger?.nativeId);
      if(sample){
        const ended=!contacts.has(sample.identifier);
        // Native moves fill gaps in the pointer stream. Either stream may deliver the lift first.
        if(ended || event.type==='touchmove' && event.timeStamp-this.pointerSampleTime>=32){
          this.sampleNativeFinger(sample,event.timeStamp,ended);
        }
        if(ended && event.type==='touchend' && this.tap?.id===this.pointer)this.resolveTap(this.local(sample),event.timeStamp);
        if(ended)this.finish(event.type!=='touchcancel');
      }
      if(this.finger)return;
    }else if(mayBegin && contacts.size===1 && this.fingerWriting && !this.active && this.settings()){
      const [id,pos]=contacts.entries().next().value!;
      this.cursor.dataset.device='touch';
      this.begin(this.fingerPoint(pos,event.timeStamp),pos,undefined,{nativeId:id});
      return;
    }
    if(changed || !this.gesture){if(contacts.size || this.gesture)this.startGesture();}
    else this.updateGesture();
  }
  private sampleNativeFinger(touch:Touch,time:number,ending:boolean){
    const stroke=this.active!,last=stroke.points.at(-1)!,pos=this.local(touch),p=this.fingerPoint(pos,time);
    if(p.t<last.t || p.x===last.x && p.y===last.y)return;
    stroke.points.push(p);
    if(ending)this.adjustHeld(p);else{
      this.trackHold(p);this.predicted=[];this.preview(p,pos,true);this.schedule(true);
    }
  }
  private adjustHeld(p:Point) {
    const held=this.heldShape,s=this.active;
    if(!held || !s)return;
    const near=Math.hypot(held.anchor.x-p.x,held.anchor.y-p.y)*this.camera.zoom<=3;
    s.shape=near ? held.shape : adjustShape(held.shape,held.anchor,p);
  }
  private cancelCue() {
    clearTimeout(this.aiTimer);this.aiDue=0;
    if(this.aiCue){
      this.aiCue=undefined;this.assist?.cue(null);
      this.rendered=0;this.full=true;this.schedule();
    }
  }
  private armAssistant(pressure:number,delay=pressure>=.68?500:720){
    const active=this.active,assist=this.assist;
    const source=this.pressedMark ?? active;
    if(!source || !assist || source.tool==='eraser')return;
    clearTimeout(this.aiTimer);
    this.aiDue=performance.now()+delay;
    this.aiTimer=setTimeout(()=>{
      if(this.active!==active)return;
      const knot=inkKnot(source,this.camera.zoom);
      if(!knot)return;
      const cue=cueAt(source,knot,this.camera);
      this.aiCue=cue;this.pencilPreview.reset();this.full=true;this.predicted=[];this.hide();this.schedule();assist.cue(cue);
      this.aiTimer=setTimeout(()=>{
        if(this.active!==active || this.aiCue!==cue)return;
        this.consumed=true;this.aiCue=undefined;
        assist.open(cue,this.pressedMark);this.recent=undefined;
      },1150);
    },delay);
  }
  private trackHold(p:Point) {
    const s=this.active, a=this.holdAnchor;
    if(!s || !a || s.tool==='eraser')return;
    if(this.consumed)return;
    if(Math.hypot(p.x-a.x,p.y-a.y)*this.camera.zoom<3){
      if(!this.aiCue && p.p>=.68 && this.aiDue>performance.now()+240)this.armAssistant(p.p,240);
      if(this.heldShape)this.adjustHeld(p);
      return;
    }
    this.cancelCue();this.pressedMark=undefined;
    this.armAssistant(p.p);
    if(this.heldShape){this.holdAnchor=p;this.adjustHeld(p);return;}
    this.holdAnchor=p;
    clearTimeout(this.holdTimer);
    this.holdTimer=setTimeout(()=>{
      if(this.active!==s)return;
      const shape=fitShape(s.points,this.camera.zoom);
      if(!shape)return;
      this.pendingInk=union(this.pendingInk,bounds(s.points,s.size));
      this.pencilPreview.finish(s,this.camera,this.ratio);this.heldShape={shape,anchor:s.points.at(-1)!};s.shape=shape;
      this.predicted=[];this.schedule();
    },450);
  }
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
      if(ending)this.adjustHeld(p);else this.trackHold(p);
    }
    const future=ending || stroke.shape ? [] : (e.getPredictedEvents?.() ?? []).map(p=>this.sample(p,at(p)));
    this.predicted=predictedTip(stroke.points,future,this.cadence,this.camera.zoom);
    // Give the short forecast one presentation opportunity, even when its distance was clipped.
    if(this.predicted.length) this.predictionExpiry=e.timeStamp+2*this.cadence;
  }
  private move = (e:PointerEvent) => {
    if(e.pointerType==='touch' && this.finger && e.pointerId===this.pointer && this.active){
      if(!this.nativeHands)this.touches.set(e.pointerId,this.local(e));
      this.pointerSampleTime=e.timeStamp;this.append(e);this.schedule(true);this.pointerPreview(e,true);
      return;
    }
    if (e.pointerType==='touch' || this.panMouse===e.pointerId) {
      const pos=this.local(e),hand=this.handPointers.get(e.pointerId);
      if(hand){
        if(e.timeStamp<hand.time)return;
        hand.pos=pos;hand.time=e.timeStamp;
      }
      const id=this.nativeHands?hand?.nativeId:e.pointerId;
      if(id!==undefined && this.touches.has(id)){
        this.touches.set(id,pos);this.updateGesture();
      }
      return;
    }
    if(e.pointerType!=='pen' && e.pointerType!=='mouse'){
      if(!this.active && this.canHover(e))this.pointerPreview(e,false);
      return;
    }
    const contact=!!(e.buttons&1) || e.pressure>0;
    const pos=this.local(e), p=this.sample(e,pos);
    if(e.pointerType==='pen' && contact && (!this.active || this.finger) && p.t>=this.lastEnd) this.begin(p,pos,e.pointerId,undefined,e.isTrusted?e.timeStamp:undefined);
    if(e.pointerType==='pen' && contact && this.active && this.pointer===undefined && this.penTouch!==undefined) this.pointer=e.pointerId;
    if (e.pointerId===this.pointer && this.active && p.t>=this.active.points[0].t) {
      if(!contact){this.lastEnd=p.t;this.finish();this.pointerPreview(e,false);return;}
      const samples=e.getCoalescedEvents?.() ?? [];
      this.pointerSampleTime=p.t;this.append(e,false,samples);this.schedule(true);
      this.pointerPreview(e,true,samples);
    } else if (!this.active) this.pointerPreview(e,false);
  };
  private resolveTap(p:XY,time:number){
    const tap=this.tap;
    this.tap=undefined;
    if(!tap || Math.hypot(p.x-tap.pos.x,p.y-tap.pos.y)>5)return;
    const point={x:this.camera.x+p.x/this.camera.zoom,y:this.camera.y+p.y/this.camera.zoom};
    if(tap.edit && !this.settings())this.editAt(point);
    else if(time-tap.time<400 && this.onFileTap?.(point,tap.file) && (tap.id===this.pointer || this.finger)){
      // Discard only the provisional dot. A drag keeps its normal ink/eraser behavior.
      this.finish(false);
    }
  }
  private up = (e:PointerEvent) => {
    if(this.tap?.id===e.pointerId)this.resolveTap(this.local(e),e.timeStamp);
    if(this.panMouse===e.pointerId){this.panMouse=undefined;this.touches.delete(e.pointerId);this.startGesture();return;}
    if (e.pointerType==='touch') {
      if(this.finger && e.pointerId===this.pointer && this.active && e.timeStamp>=this.active.points[0].t){
        this.append(e,true);this.finish();
      }
      const id=this.nativeHands?this.handPointers.get(e.pointerId)?.nativeId:e.pointerId;
      this.handPointers.delete(e.pointerId);
      if(id!==undefined && this.touches.has(id)){
        this.touches.set(id,this.local(e));this.updateGesture();
        // Native end provides both final contact positions in one event.
        if(!this.nativeHands){this.touches.delete(id);this.startGesture();}
      }
      return;
    }
    if ((e.pointerType!=='pen' && e.pointerType!=='mouse') || e.pointerId!==this.pointer || !this.active || e.timeStamp<this.active.points[0].t) return;
    this.append(e,true); this.lastEnd=e.timeStamp; this.finish();
  };
  private cancel = (e:PointerEvent) => {
    this.handPointers.delete(e.pointerId);
    this.tap=undefined;if(this.panMouse===e.pointerId)this.panMouse=undefined;
    if(this.finger && e.pointerId===this.pointer)this.finish(false);
    if(!this.nativeHands && this.touches.has(e.pointerId))this.finishPinch(false);
    if (!this.nativeHands && this.touches.delete(e.pointerId)) this.startGesture();
    if ((e.pointerType==='pen' || e.pointerType==='mouse') && e.pointerId===this.pointer && this.active && e.timeStamp>=this.active.points[0].t) {this.lastEnd=e.timeStamp;this.finish();}
  };
  private interrupt() { this.finishPinch(false);this.tap=undefined;this.panMouse=undefined;this.finish();this.cancelCue();this.pressedMark=undefined;this.consumed=false;this.nativeHands=false;this.handPointers.clear();this.ignoredHands.clear(); this.touches.clear(); this.gesture=undefined; this.hide();if(this.interactiveNavigation)this.settleNavigation(); }
  finish(keep=true) {
    if(!keep)discardPencil(this.canvas);
    if (!this.active) return;
    cancelAnimationFrame(this.pencilFrame);this.pencilFrame=0;
    const consumed=!keep || this.consumed || !!(this.aiCue && this.pressedMark);
    this.consumed=false;this.cancelCue();this.pressedMark=undefined;
    clearTimeout(this.holdTimer);this.holdAnchor=undefined;this.heldShape=undefined;
    // Re-anchor the shadow on the same lift that commits the ink.
    this.lastPosition=this.lastVector=undefined;
    const end=this.active.points.at(-1)!;
    this.placeCursor({x:(end.x-this.camera.x)*this.camera.zoom,y:(end.y-this.camera.y)*this.camera.zoom},Math.max(end.t,this.positionTime));
    if(this.lastPreview)this.pendingInk=union(this.pendingInk,this.lastPreview);
    const s=this.active;
    if(!consumed)this.pencilPreview.finish(s,this.camera,this.ratio);
    else this.pencilPreview.reset();
    if(!keep){this.full=true;this.rendered=0;}
    if(this.active)finishWriting();
    this.active=undefined; this.pointer=undefined; this.penTouch=undefined;this.finger=undefined;this.pointerSampleTime=-Infinity; this.predicted=[]; this.lastPreview=undefined;

    if(!consumed){
      this.commit(s);
      if(this.assist && s.tool!=='eraser')this.recent={stroke:s,at:performance.now()};
    }
    this.schedule();
    this.hideTimer=setTimeout(()=>this.hide(),140);
  }
  private palm(width:number,height:number) {
    // A normal iPad finger can cover 44 CSS px. Pen contact already suppresses every hand.
    return Math.max(width,height)>105 || Math.min(width,height)>70;
  }
  onFilePinch?:(a:XY,b:XY)=>{move:(a:XY,b:XY)=>void;end:(commit:boolean)=>void}|undefined;
  private filePinch?:ReturnType<NonNullable<Drawing['onFilePinch']>>;
  onPageSwipe?:(point:XY)=>((step:number)=>void)|undefined;
  private swipe?:{turn:(step:number)=>void;dx:number};
  private handPoints(){
    const {x,y,zoom}=this.camera;
    return [...this.touches.values()].map(p=>({x:x+p.x/zoom,y:y+p.y/zoom}));
  }
  private finishPinch(commit:boolean){
    this.filePinch?.end(commit);this.filePinch=undefined;
    if(!commit)this.swipe=undefined;
  }
  private pair() {
    const [a,b]=this.touches.values();
    return a && b ? {pos:{x:(a.x+b.x)/2,y:(a.y+b.y)/2},distance:Math.max(1,Math.hypot(a.x-b.x,a.y-b.y))} : a ? {pos:a,distance:0} : undefined;
  }
  private startGesture() {
    this.finishPinch(true);
    const pair=this.pair();
    const previous=this.swipe;
    this.swipe=undefined;
    if(!pair && previous && Math.abs(previous.dx)>=42)previous.turn(previous.dx<0?1:-1);
    if(pair && !pair.distance && this.panMouse===undefined && !this.active && !this.fingerWriting && !this.gesture?.distance && this.onPageSwipe){
      const turn=this.onPageSwipe(this.handPoints()[0]);
      if(turn)this.swipe={turn,dx:0};
    }
    if(pair?.distance && !this.active && this.onFilePinch){
      const [a,b]=this.handPoints();
      this.filePinch=this.onFilePinch(a,b);
      if(this.filePinch && this.interactiveNavigation)this.settleNavigation();
    }
    if(!pair && this.interactiveNavigation)this.settleNavigation();
    if(!this.active){
      this.cancelCue();this.consumed=false;this.pressedMark=undefined;
      if(pair && !pair.distance && this.panMouse===undefined && this.assist && this.recent){
        this.pressedMark=this.recentAt({x:this.camera.x+pair.pos.x/this.camera.zoom,y:this.camera.y+pair.pos.y/this.camera.zoom});
        if(this.pressedMark)this.armAssistant(.5);
      }
    }
    this.gesture=pair ? {...pair,camera:{...this.camera}} : undefined; this.hide();
  }
  private updateGesture() {
    const pair=this.pair(), g=this.gesture;
    if (!g || !pair || this.consumed) return;
    if(this.filePinch){
      const [a,b]=this.handPoints();
      if(b)this.filePinch.move(a,b);
      return;
    }
    if(this.swipe){
      const dx=pair.pos.x-g.pos.x,dy=pair.pos.y-g.pos.y;
      if(Math.hypot(dx,dy)<6 || Math.abs(dx)>Math.abs(dy)*1.35){
        this.swipe.dx=dx;return;
      }
      this.swipe=undefined;
    }
    const z=g.distance ? clamp(g.camera.zoom*pair.distance/g.distance,0.125,8) : g.camera.zoom;
    // Keep the initial world-space anchor under the current contact midpoint.
    const scale=z/g.camera.zoom;
    const x=g.camera.x+(g.pos.x*scale-pair.pos.x)/z;
    const y=g.camera.y+(g.pos.y*scale-pair.pos.y)/z;
    if(x===this.camera.x && y===this.camera.y && z===this.camera.zoom)return;
    if(this.pressedMark && (g.distance || Math.hypot(pair.pos.x-g.pos.x,pair.pos.y-g.pos.y)>=4)){
      this.cancelCue();this.pressedMark=undefined;
    }
    this.camera={x,y,zoom:z};
    this.changed(true);
  }
  zoom(z:number, pos:XY={x:this.canvas.clientWidth/2,y:this.canvas.clientHeight/2},interactive=false) {
    if (this.active) return;
    z=clamp(z,0.125,8);
    this.camera={x:this.camera.x+pos.x/this.camera.zoom-pos.x/z,y:this.camera.y+pos.y/this.camera.zoom-pos.y/z,zoom:z};
    this.hide(); this.changed(interactive);
  }
  panBy(dx:number,dy:number){
    if(this.active || (!dx && !dy))return;
    this.camera={x:this.camera.x+dx/this.camera.zoom,y:this.camera.y+dy/this.camera.zoom,zoom:this.camera.zoom};
    this.changed(true);
  }
  wheel=(e:WheelEvent)=>{
    e.preventDefault(); if (this.active) return;
    if (e.ctrlKey || e.metaKey) this.zoom(this.camera.zoom*Math.exp(-e.deltaY*0.012),this.local(e),true);
    else { const unit=e.deltaMode===1 ? 16 : e.deltaMode===2 ? this.canvas.clientHeight : 1;
      this.panBy(e.deltaX*unit,e.deltaY*unit); }
  };
  private pixels(box:Box):Box {
    const {x,y,zoom}=this.camera, k=this.ratio*zoom;
    return {x:Math.max(0,Math.floor((box.x-x)*k)-2),y:Math.max(0,Math.floor((box.y-y)*k)-2),
      right:Math.min(this.canvas.width,Math.ceil((box.right-x)*k)+2),bottom:Math.min(this.canvas.height,Math.ceil((box.bottom-y)*k)+2)};
  }
  private paint() {
    if(this.gpu){
      const full=this.full,screen={x:0,y:0,right:this.canvas.width,bottom:this.canvas.height};
      const stroke=this.aiCue || this.consumed || this.localPencil() ? undefined : this.active;
      const baseArea=full ? screen : this.pendingInk && this.pixels(this.pendingInk);
      if(!stroke && !baseArea && !this.lastPreview)return;
      const start=this.rendered;
      const segment=stroke && (stroke.shape ? strokeBounds(stroke) : bounds(stroke.points.slice(Math.max(0,start-2)),stroke.size));
      const oldTip=this.lastPreview;
      this.lastPreview=stroke && (stroke.shape ? segment : bounds([stroke.points.at(-1)!,...this.predicted],stroke.size));
      let dirty=this.pendingInk;
      if(segment)dirty=union(dirty,segment);
      if(oldTip)dirty=union(dirty,oldTip);
      if(this.lastPreview)dirty=union(dirty,this.lastPreview);
      const damage=full ? screen : dirty && this.pixels(dirty);
      if(!damage)return;
      this.gpu.draw(this.scene,this.camera,this.ratio,screen.right,screen.bottom,baseArea,damage,stroke,this.predicted,full);
      this.rendered=stroke?.points.length ?? 0;
      this.full=false;this.pendingInk=undefined;
      return damage;
    }
    const ctx=this.canvas.getContext('2d')!, {x,y,zoom}=this.camera, k=this.ratio*zoom, s=this.aiCue || this.consumed ? undefined : this.active;
    const screen={x:0,y:0,right:this.canvas.width,bottom:this.canvas.height};
    const full=this.full;
    let dirty=this.pendingInk;
    this.full=false; this.pendingInk=undefined;
    if(full)this.scene.paint(ctx,this.camera,this.ratio,screen);
    if (!s) {
      if(!full && dirty){
        const area=this.pixels(dirty);
        if(area.right>area.x && area.bottom>area.y){this.scene.paint(ctx,this.camera,this.ratio,area);return area;}
      }
      return full ? screen : undefined;
    }
    if(s.shape){
      const box=strokeBounds(s);
      dirty=union(dirty,box);
      if(this.lastPreview)dirty=union(dirty,this.lastPreview);
      this.lastPreview=box;
      if(!full)this.scene.paint(ctx,this.camera,this.ratio,this.pixels(dirty));
      ctx.save();ctx.setTransform(k,0,0,k,-x*k,-y*k);drawStroke(ctx,s);ctx.restore();
      return full ? screen : this.pixels(dirty);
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
      mask.save(); mask.setTransform(k,0,0,k,-x*k,-y*k); mask.fillStyle=pigment(mask,s.tool,s.color);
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
      temp.save(); temp.setTransform(k,0,0,k,-x*k-area.x,-y*k-area.y); temp.fillStyle=pigment(temp,s.tool,s.color);
      temp.fill(inkPath(s,tip)); temp.restore();
      ctx.drawImage(scratch,0,0,w,h,area.x,area.y,w,h);
    } else {
      ctx.drawImage(this.mask,area.x,area.y,w,h,area.x,area.y,w,h);
      if(tip.length) {
        ctx.setTransform(k,0,0,k,-x*k,-y*k); ctx.fillStyle=pigment(ctx,s.tool,s.color);
        ctx.fill(inkPath(s,tip));
      }
    }
    ctx.restore();return full ? screen : area;
  }
}
