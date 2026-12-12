import type { NavigationPaper } from './render/navigation-paper';
import type { LensAtlas } from './render/lens-texture';
import type { Box, Camera } from './ink';
import type { PencilPreview } from './render/pencil-preview';
import type { GlassEngine, GlassView } from './vendor/liquid-glass/engine';
import type { pageFrames } from './documents';
import { rotateCanvas } from './rotation';

let lensRenderer:typeof import('./render/live-lens')|undefined;
let paper:HTMLCanvasElement|undefined, liveInk:PencilPreview|undefined, camera:Camera={x:0,y:0,zoom:1};
let intro:Promise<void>|undefined;
export function deferGlassDuringIntro(){
  let resume!:()=>void;
  intro=new Promise(resolve=>{resume=resolve;});
  return ()=>{intro=undefined;resume();};
}
const surfaces=new Map<HTMLElement,(area?:Box)=>void>();
type PaperTransform={x:number;y:number;ratio:number};
let movingPaper=false,liveStroke=false;
let transform:PaperTransform={x:0,y:0,ratio:1};
let glassEngine:GlassEngine|null=null;

// Paint the new camera before the engine samples its lenses in this same animation frame.
export function cameraFrame(paint:()=>void){
  if(glassEngine)return glassEngine.drive(()=>{paint();return false;});
  const frame=requestAnimationFrame(paint);
  return ()=>cancelAnimationFrame(frame);
}
export function navigationPainted(view:Camera,mapping:PaperTransform){
  movingPaper=true;liveStroke=false;paper=undefined;liveInk=undefined;camera=view;transform=mapping;
  if(atlas)lensRenderer?.drawPaperLenses(atlas,camera,source?.navigationGlassScale);
  for(const refresh of surfaces.values())refresh();
}
export function paperPainted(canvas:HTMLCanvasElement,view:Camera,area:Box,ratio:number,overlay?:PencilPreview,stroke=false) {
  liveStroke=stroke;
  movingPaper=false;paper=canvas;liveInk=overlay;camera=view;transform={x:0,y:0,ratio};
  const css={x:area.x/ratio,y:area.y/ratio,right:area.right/ratio,bottom:area.bottom/ratio};
  if(stroke)lensRenderer?.previewInk(css);
  else if(atlas)lensRenderer?.drawPaperLenses(atlas,camera);
  for(const refresh of surfaces.values())refresh(css);
}

type PageFrame=ReturnType<typeof pageFrames>[number];
const pages=new Map<HTMLImageElement|HTMLCanvasElement,PageFrame>();
export function glassPage(img:HTMLImageElement|HTMLCanvasElement,frame:PageFrame) {
  const refresh=()=>{
    pagesRevision++;
    if(source && !pageFrame)pageFrame=requestAnimationFrame(()=>{
      pageFrame=0;
      if(!source)return;
      prepareGlass(source);
      if(atlas && !liveStroke)lensRenderer?.drawPaperLenses(atlas,camera,movingPaper?source?.navigationGlassScale:1);
    });
    for(const update of surfaces.values())update();
  };
  pagesRevision++;pages.set(img,frame);img.addEventListener('load',refresh);
  if(img instanceof HTMLCanvasElement)refresh();
  return {update(next:PageFrame){
    pages.set(img,next);
    if(next.doc!==frame.doc)refresh();
    frame=next;
  },destroy(){pages.delete(img);img.removeEventListener('load',refresh);refresh();}};
}

const gridTile=document.createElement('canvas');
let gridKey='';
function paintBackground(back:CanvasRenderingContext2D,camera:Camera,ox:number,oy:number,W:number,H:number,host:Element|null){
  const style=host && getComputedStyle(host);
  const pattern=host ? document.documentElement.dataset.paperPattern : 'dots';
  back.fillStyle=style?.getPropertyValue('--paper-base').trim() || '#f6f7f9';
  back.fillRect(0,0,W,H);
  if(pattern!=='blank'){
    const grid=24*camera.zoom;
    const mark=style?.getPropertyValue('--paper-mark').trim() || '#c9cdd3';
    const key=[grid,mark,pattern].join('/');
    if(key!==gridKey){
      gridKey=key;
      const pixels=Math.ceil(grid*2);
      gridTile.width=gridTile.height=pixels;
      const tile=gridTile.getContext('2d')!;
      tile.fillStyle=mark;
      if(pattern==='lines'){
        const thickness=1.1*pixels/grid;
        tile.fillRect(0,(pixels-thickness)/2,pixels,thickness);
      }else{
        tile.beginPath();tile.arc(pixels/2,pixels/2,.7*pixels/grid,0,2*Math.PI);tile.fill();
      }
    }
    const tiled=back.createPattern(gridTile,'repeat')!;
    const scale=grid/gridTile.width;
    tiled.setTransform(new DOMMatrix([scale,0,0,scale,(-camera.x*camera.zoom-ox)%grid,(-camera.y*camera.zoom-oy)%grid]));
    back.fillStyle=tiled;back.fillRect(0,0,W,H);
  }
  for(const [img,{doc,box:b,rect,page}] of pages){
    const x=(b.x-camera.x)*camera.zoom-ox,y=(b.y-camera.y)*camera.zoom-oy;
    const w=(b.right-b.x)*camera.zoom,h=(b.bottom-b.y)*camera.zoom;
    if(img instanceof HTMLImageElement && (!img.complete || !img.naturalWidth) || x>=W || y>=H || x+w<=0 || y+h<=0)continue;
    back.save();
    back.translate(-camera.x*camera.zoom-ox,-camera.y*camera.zoom-oy);back.scale(camera.zoom,camera.zoom);
    rotateCanvas(back,doc);
    back.drawImage(img,rect.x,rect.y,page.width,page.height);
    back.restore();
  }
}

let atlas:LensAtlas|undefined,atlasRevision=-1,source:NavigationPaper|undefined,pagesRevision=0,atlasPages=-1;
let liveViews=0,pageFrame=0;
new MutationObserver(()=>{
  atlasRevision=-1;
  if(source && !liveStroke){
    prepareGlass(source);
    if(atlas)lensRenderer?.drawPaperLenses(atlas,camera,movingPaper?source?.navigationGlassScale:1);
  }
  for(const update of surfaces.values())update();
}).observe(document.documentElement,{attributeFilter:['data-paper-pattern','data-paper-color','data-theme']});

export function prepareGlass(paper:NavigationPaper){
  const origin=paper.origin;
  if(source!==paper){source=paper;atlasRevision=-1;}
  if(!origin || !liveViews || (atlasRevision===paper.revision && atlasPages===pagesRevision))return;
  const canvas=atlas?.canvas ?? document.createElement('canvas');
  const {width,height}=paper.extent;
  const ratio=Math.min(1,Math.sqrt(768*1024/(width*height)));
  const w=Math.ceil(width*ratio),h=Math.ceil(height*ratio);
  if(canvas.width!==w)canvas.width=w;
  if(canvas.height!==h)canvas.height=h;
  const ctx=canvas.getContext('2d',{alpha:false})!;
  const last=paper.lastPaint,kx=w/width,ky=h/height;
  const dirty=atlas?.origin===origin && atlasRevision+1===paper.revision && atlasPages===pagesRevision && last;
  const x=dirty?Math.max(0,Math.floor(dirty.x*kx)-1):0;
  const y=dirty?Math.max(0,Math.floor(dirty.y*ky)-1):0;
  const right=dirty?Math.min(w,Math.ceil(dirty.right*kx)+1):w;
  const bottom=dirty?Math.min(h,Math.ceil(dirty.bottom*ky)+1):h;
  const version=(atlas?.version??0)+1;
  const damage=dirty?{x,y,right,bottom}:undefined;
  // The atlas coordinates are stable, but only rasterize a patch when a lens will upload it.
  // The same backing canvas can stage several disjoint lenses in the current browser frame.
  const host=paper.layer.closest('main.personal-paper');
  atlas={canvas,origin,width,height,version,damage,paint(px,py,pw,ph){
    const ox=px/kx,oy=py/ky,W=pw/kx,H=ph/ky;
    ctx.setTransform(kx,0,0,ky,px,py);
    ctx.save();ctx.beginPath();ctx.rect(0,0,W,H);ctx.clip();
    paintBackground(ctx,origin,ox,oy,W,H,host);
    paper.drawInk(ctx,ox,oy,W,H);
    ctx.restore();
  }};
  source=paper;atlasRevision=paper.revision;atlasPages=pagesRevision;
}
export function warmGlass(paper:NavigationPaper){
  prepareGlass(paper);
  if(atlas && !movingPaper && !liveStroke)lensRenderer?.drawPaperLenses(atlas,camera);
}
// Several optical components can finish in the same engine frame. Present their
// final parameters together before the browser composites the frame.
let glassDrawQueued=false;
function presentGlass(){
  if(glassDrawQueued)return;
  glassDrawQueued=true;
  queueMicrotask(()=>{
    glassDrawQueued=false;
    if(!source || liveStroke)return;
    prepareGlass(source);
    if(atlas)lensRenderer?.drawPaperLenses(atlas,camera,movingPaper?source?.navigationGlassScale:1);
  });
}
export function releaseGlass(paper:NavigationPaper){
  if(source!==paper)return;
  if(atlas)atlas.canvas.width=atlas.canvas.height=1;
  cancelAnimationFrame(pageFrame);pageFrame=0;source=atlas=undefined;movingPaper=liveStroke=false;
}

// Svelte host for the upstream clear-glass shader. Only the patch of paper under this control is textured.
export function glass(host:HTMLElement,offset=0) {
  let disposed=false, stop=()=>{}, move=()=>{};
  const load=()=>Promise.all([import('./vendor/liquid-glass/engine'),import('./render/live-lens')]);
  void (intro?intro.then(load):load()).then(([{getGlassEngine,stepSpring},renderer])=>{
    lensRenderer=renderer;
    if(disposed)return;
    const engine=glassEngine=getGlassEngine();
    if(!engine)return;
    const canvas=document.createElement('canvas');
    const ctx=canvas.getContext('2d');
    if(!ctx)return;
    canvas.className='glass-surface';canvas.setAttribute('aria-hidden','true');host.prepend(canvas);
    const selectable=host.classList.contains('selection'),menu=host.classList.contains('menu-skin');
    const spring={x:offset,v:0},pad=8;
    const embedded=host.closest('.demo-board');
    const personal=host.closest('main.personal-paper');
    let box=host.getBoundingClientRect();
    const direct=!embedded && host.matches('.tools,.selection,.edits')?renderer.liveLens(canvas):undefined;
    if(direct)liveViews++;
    function paintPatch(back:CanvasRenderingContext2D,box:DOMRect,w:number,h:number){
      const origin=embedded?.getBoundingClientRect();
      const ox=box.left-(origin?.left ?? 0)-pad,oy=box.top-(origin?.top ?? 0)-pad,W=w+2*pad,H=h+2*pad;
      paintBackground(back,camera,ox,oy,W,H,personal);
      if(movingPaper && source){
        const {x,y,ratio}=transform;
        back.save();back.scale(1/ratio,1/ratio);
        source.drawInk(back,(ox-x)*ratio,(oy-y)*ratio,W*ratio,H*ratio);
        back.restore();
      }else if(paper){
        const {ratio,x,y}=transform;
        back.drawImage(paper,(ox-x)*ratio,(oy-y)*ratio,W*ratio,H*ratio,0,0,W,H);
        liveInk?.paintPatch(back,ox,oy,W,H,ratio,ratio);
      }
    }
    const refresh=(area?:Box,geometry=false)=>{
      // While the resident texture is on screen, the other backend must not
      // rasterize the same lens in response to global pointer/light events.
      view.visible=!movingPaper || !canvas.hidden || geometry;
      if(!view.visible)return;
      if(!embedded && area && (area.right<box.left-pad || area.x>box.right+pad || area.bottom<box.top-pad || area.y>box.bottom+pad))return;
      if(canvas.hidden && !liveStroke && !geometry)return;
      view.repaint=true;if(geometry)view.dirty=true;engine.wake();
    };
    const view:GlassView={
      canvas,ctx,dirty:true,visible:true,eventBackdrop:!embedded,button:host.tagName==='BUTTON',
      step(dt,still){
        if(!selectable)return false;
        const moving=still?false:stepSpring(spring,offset,{omega:27,zeta:.77},dt);
        if(still)spring.x=offset;
        host.style.transform='translateY('+spring.x+'px)';
        return moving;
      },
      lens(){
        if(menu && host.hasAttribute('data-card'))return null;
        box=host.getBoundingClientRect();
        // Geometry is in the host's local coordinate space, even during a CSS transform.
        const w=host.offsetWidth,h=host.offsetHeight;
        if(!w || !h)return null;
        // A visible per-control canvas is the fallback when there is no
        // composited toolbar. Scale its backing pixels, keeping the CSS box.
        const q=movingPaper && !canvas.hidden && !embedded && host.matches('.tools,.selection,.edits') ?
          source?.navigationGlassScale ?? 1 : 1;
        const scale=q===1?'':String(1/q);
        if(canvas.style.scale!==scale){
          canvas.style.transformOrigin='0 0';
          canvas.style.scale=scale;
        }
        const short=Math.min(w,h),rx=w/2,ry=h/2,r=Math.min(short/2,parseFloat(getComputedStyle(host).borderTopLeftRadius)||26);
        const card=menu ? Number(host.style.getPropertyValue('--menu-card')) : 0;
        const unit=menu ? Number(host.style.getPropertyValue('--menu-unit')) || short/120 : short/120;
        return {left:-pad-host.clientLeft,top:-pad-host.clientTop,width:(w+2*pad)*q,height:(h+2*pad)*q,
          unit:unit*q,cx:(rx+pad)*q,cy:(ry+pad)*q,hx:rx*q,hy:ry*q,radius:r*q,bodyX:0,bevel:Math.min(50.4,r/(short/120)*1.2),
          band:r<short/2 ? 17.64 : undefined,
          shadow:.066,shadowSoftness:20.4,shadowOffset:11,strength:1-card,edgeClear:.2,cursorLight:card<.5,
          ...(menu && {tune:{bendCurve:1.6+10.4*card,bendDepth:1-.3*card,saturation:1+.5*card,frostEdge:1.15,fresnel:1-card},
            border:[0,0,0] as [number,number,number],borderAlpha:.08*card,borderWidth:.3}),
          screenX:box.x+rx,screenY:box.y+ry,surface:[.965,.97,.975],color:selectable?[.70,.83,1]:[1,1,1],
          refraction:{refract:44,magnify:0,dispersion:.12*(1-card),blurCenter:.35,blurEdge:2.2,
            ...(menu && {blur:10.25*card,blurMix:.89}),
            frost:selectable ? .53 : .20+.40*card,paint(back){
              if(q!==1)back.scale(q,q);
              paintPatch(back,box,w,h);
            }}
        };
      },
      drawn(){if(!host.hasAttribute('data-glass-ready'))host.dataset.glassReady='';if(direct)presentGlass();},
      lost(){delete host.dataset.glassReady;}
    };
    move=()=>refresh(undefined,true);
    const observer=new ResizeObserver(move);observer.observe(host);
    if(menu)host.addEventListener('glassgeometry',move);
    surfaces.set(host,refresh);engine.add(view);
    stop=()=>{host.removeEventListener('glassgeometry',move);observer.disconnect();surfaces.delete(host);if(direct){liveViews--;direct.close();}engine.remove(view);canvas.remove();};
  }).catch(()=>{/* The CSS material stays available if the GPU module cannot load. */});
  return {update(value:number){offset=value;move();},destroy(){disposed=true;stop();}};
}
