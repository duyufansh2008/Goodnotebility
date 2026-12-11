import type { Box, Camera } from './ink';
import type { PencilPreview } from './render/pencil-preview';
import type { GlassView } from './vendor/liquid-glass/engine';
import type { pageFrames } from './documents';
import { rotateCanvas } from './rotation';

let paper:HTMLCanvasElement|undefined, liveInk:PencilPreview|undefined, camera:Camera={x:0,y:0,zoom:1};
let intro:Promise<void>|undefined;
export function deferGlassDuringIntro(){
  let resume!:()=>void;
  intro=new Promise(resolve=>{resume=resolve;});
  return ()=>{intro=undefined;resume();};
}
const surfaces=new Map<HTMLElement,(area?:Box)=>void>();
let navigating=false;
export function setGlassNavigation(moving:boolean){
  if(navigating===moving)return;
  navigating=moving;
  if(!moving)for(const [host,refresh] of surfaces){
    delete host.dataset.glassReady;
    refresh();
  }
}
export function paperPainted(canvas:HTMLCanvasElement,view:Camera,area:Box,ratio:number,overlay?:PencilPreview) {
  paper=canvas;liveInk=overlay;camera=view;
  const css={x:area.x/ratio,y:area.y/ratio,right:area.right/ratio,bottom:area.bottom/ratio};
  for(const refresh of surfaces.values())refresh(css);
}

type PageFrame=ReturnType<typeof pageFrames>[number];
const pages=new Map<HTMLImageElement,PageFrame>();
export function glassPage(img:HTMLImageElement,frame:PageFrame) {
  const refresh=()=>{for(const update of surfaces.values())update();};
  pages.set(img,frame);img.addEventListener('load',refresh);
  return {update(next:PageFrame){
    pages.set(img,next);
    if(next.doc!==frame.doc)refresh();
    frame=next;
  },destroy(){pages.delete(img);img.removeEventListener('load',refresh);refresh();}};
}

// Svelte host for the upstream clear-glass shader. Only the patch of paper under this control is textured.
export function glass(host:HTMLElement,offset=0) {
  let disposed=false, stop=()=>{}, move=()=>{};
  const load=()=>import('./vendor/liquid-glass/engine');
  void (intro?intro.then(load):load()).then(({getGlassEngine,stepSpring})=>{
    if(disposed)return;
    const engine=getGlassEngine();
    if(!engine)return;
    const canvas=document.createElement('canvas');
    const ctx=canvas.getContext('2d');
    if(!ctx)return;
    canvas.className='glass-surface';canvas.setAttribute('aria-hidden','true');host.prepend(canvas);
    const selectable=host.classList.contains('selection'),menu=host.classList.contains('menu-skin');
    const spring={x:offset,v:0},pad=8;
    let box=host.getBoundingClientRect();
    const refresh=(area?:Box)=>{
      if(navigating)return;
      if(area && (area.right<box.left-pad || area.x>box.right+pad || area.bottom<box.top-pad || area.y>box.bottom+pad))return;
      view.repaint=true;view.dirty=true;engine.wake();
    };
    const view:GlassView={
      canvas,ctx,dirty:true,visible:true,button:host.tagName==='BUTTON',
      step(dt,still){
        if(!selectable)return false;
        const moving=still?false:stepSpring(spring,offset,{omega:27,zeta:.77},dt);
        if(still)spring.x=offset;
        host.style.transform='translateY('+spring.x+'px)';
        return moving;
      },
      lens(){
        if(navigating)return null;
        if(menu && host.hasAttribute('data-card'))return null;
        box=host.getBoundingClientRect();
        // Geometry is in the host's local coordinate space, even during a CSS transform.
        const w=host.offsetWidth,h=host.offsetHeight;
        if(!w || !h)return null;
        const short=Math.min(w,h),rx=w/2,ry=h/2,r=Math.min(short/2,parseFloat(getComputedStyle(host).borderTopLeftRadius)||26);
        const card=menu ? Number(host.style.getPropertyValue('--menu-card')) : 0;
        const unit=menu ? Number(host.style.getPropertyValue('--menu-unit')) || short/120 : short/120;
        return {left:-pad-host.clientLeft,top:-pad-host.clientTop,width:w+2*pad,height:h+2*pad,
          unit,cx:rx+pad,cy:ry+pad,hx:rx,hy:ry,radius:r,bodyX:0,bevel:Math.min(50.4,r/(short/120)*1.2),
          band:r<short/2 ? 17.64 : undefined,
          shadow:.066,shadowSoftness:20.4,shadowOffset:11,strength:1-card,edgeClear:.2,cursorLight:card<.5,
          ...(menu && {tune:{bendCurve:1.6+10.4*card,bendDepth:1-.3*card,saturation:1+.5*card,frostEdge:1.15,fresnel:1-card},
            border:[0,0,0] as [number,number,number],borderAlpha:.08*card,borderWidth:.3}),
          screenX:box.x+rx,screenY:box.y+ry,surface:[.965,.97,.975],color:selectable?[.70,.83,1]:[1,1,1],
          refraction:{refract:44,magnify:0,dispersion:.12*(1-card),blurCenter:.35,blurEdge:2.2,
            ...(menu && {blur:10.25*card,blurMix:.89}),
            frost:selectable ? .53 : .20+.40*card,paint(back){
              const ox=box.left-pad,oy=box.top-pad,W=w+2*pad,H=h+2*pad;
              back.fillStyle='#f6f7f9';back.fillRect(0,0,W,H);
              const grid=24*camera.zoom;
              const start=(x:number)=>((x%grid)+grid)%grid;
              back.fillStyle='#c9cdd3';back.beginPath();
              for(let y=start(grid/2-camera.y*camera.zoom-oy);y<H;y+=grid)
                for(let x=start(grid/2-camera.x*camera.zoom-ox);x<W;x+=grid){back.moveTo(x+.7,y);back.arc(x,y,.7,0,Math.PI*2);}
              back.fill();
              for(const [img,{doc,box:b,rect,page}] of pages){
                const x=(b.x-camera.x)*camera.zoom-ox,y=(b.y-camera.y)*camera.zoom-oy;
                const w=(b.right-b.x)*camera.zoom,h=(b.bottom-b.y)*camera.zoom;
                if(!img.complete || !img.naturalWidth || x>=W || y>=H || x+w<=0 || y+h<=0)continue;
                back.save();
                back.translate(-camera.x*camera.zoom-ox,-camera.y*camera.zoom-oy);back.scale(camera.zoom,camera.zoom);
                rotateCanvas(back,doc);
                back.drawImage(img,rect.x,rect.y,page.width,page.height);
                back.restore();
              }
              if(paper && paper.clientWidth){
                const sx=paper.width/paper.clientWidth,sy=paper.height/paper.clientHeight;
                back.drawImage(paper,ox*sx,oy*sy,W*sx,H*sy,0,0,W,H);
                liveInk?.paintPatch(back,ox,oy,W,H,sx,sy);
              }
            }}
        };
      },
      drawn(){if(!navigating)host.dataset.glassReady='';},
      lost(){delete host.dataset.glassReady;}
    };
    move=()=>{refresh();};
    const observer=new ResizeObserver(()=>refresh());observer.observe(host);
    if(menu)host.addEventListener('glassgeometry',move);
    surfaces.set(host,refresh);engine.add(view);
    stop=()=>{host.removeEventListener('glassgeometry',move);observer.disconnect();surfaces.delete(host);engine.remove(view);canvas.remove();};
  }).catch(()=>{/* The CSS material stays available if the GPU module cannot load. */});
  return {update(value:number){offset=value;move();},destroy(){disposed=true;stop();}};
}
