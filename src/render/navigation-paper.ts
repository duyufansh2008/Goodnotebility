import { readRenderSettings } from './preferences.mjs';
import { union, type Box, type Camera } from '../ink';
import type { Scene } from '../scene';

// The scene's retained tiles are already rasterized. Present them directly to the
// browser compositor. Glass samples the same tiles directly into its optical atlas.
export class NavigationPaper {
  readonly layer=document.createElement('div');
  private visible:{canvas:HTMLCanvasElement;x:number;y:number;w:number;h:number}[]=[];
  extent={width:0,height:0};
  private damage?:Box;
  private anchor?:Camera;
  private width=0;
  private height=0;
  private dpr=0;
  private density=0;
  private tileQuality=1;
  // Each board mounts after leaving settings. Keep storage reads off the frame path.
  readonly navigationGlassScale=readRenderSettings().powerSaving ? .8 : 1;
  origin?:Camera;
  revision=0;
  lastPaint?:Box;

  constructor(){
    this.layer.className='navigation-paper';this.layer.setAttribute('aria-hidden','true');
  }
  private host!:HTMLElement;
  private handoff=0;
  mount(surface:HTMLElement){
    this.host=surface;
    surface.querySelector('.document-layer')!.append(this.layer);
  }
  cancelHandoff(){
    cancelAnimationFrame(this.handoff);
    this.handoff=0;
  }
  hide(worker=false){
    if(!this.host.hasAttribute('data-navigating'))return;
    if(!worker){
      this.cancelHandoff();
      this.host.removeAttribute('data-navigating');
      return;
    }
    if(this.handoff)return;
    // The OffscreenCanvas submission message may precede the compositor.
    // Keep the aligned tiles through one paint, unless a new view takes over.
    this.handoff=requestAnimationFrame(()=>{
      this.handoff=requestAnimationFrame(()=>{
        this.handoff=0;
        this.host.removeAttribute('data-navigating');
      });
    });
  }
  invalidate(area:Box){this.damage=union(this.damage,area);}
  prepare(scene:Scene,view:Camera,width:number,height:number,quality=1,settled=true){
    const dpr=window.devicePixelRatio||1;
    let origin=this.origin;
    const scale=origin?view.zoom/origin.zoom:1;
    const left=origin?(view.x-origin.x)*origin.zoom:0,top=origin?(view.y-origin.y)*origin.zoom:0;
    let area:Box|undefined;
    const resized=this.width!==width || this.height!==height || this.dpr!==dpr;
    const outside=!origin || left<0 || top<0 ||
      left+width/scale>this.extent.width || top+height/scale>this.extent.height;
    // During a pinch, keep the same world-space raster grid across small
    // zoom changes and viewport crossings. Settle on the exact final scale.
    const scaleChanged=settled ? scale!==1 : scale<.5 || scale>2;
    const restore=settled && (this.tileQuality!==quality || this.density!==this.nativeDensity(dpr,width,height));
    if(!origin || resized || outside || scaleChanged || restore){
      // Snap a moving grid to reusable octaves. Never quantize the camera.
      const zoom=settled || !origin || resized ? view.zoom :
        scaleChanged ? 2**Math.round(Math.log2(view.zoom)) : origin.zoom;
      const boxWidth=width*zoom/view.zoom,boxHeight=height*zoom/view.zoom;
      // Reuse the same 512px tiles across the padded region. A continuous
      // density change while zooming out would invalidate the entire grid.
      const native=this.nativeDensity(dpr,width,height);
      const limit=Math.min(4096/Math.max(boxWidth,boxHeight),Math.sqrt(4*1024*1024/(boxWidth*boxHeight)));
      const density=settled ? native : this.movingDensity(Math.min(native,this.density || dpr),limit);
      if(resized || scaleChanged || restore || !this.anchor || density!==this.density){
        this.density=density;
        this.tileQuality=quality;
        this.anchor=undefined;
      }
      this.width=width;this.height=height;this.dpr=dpr;
      const room=Math.max(0,Math.sqrt(9*1024*1024/(boxWidth*boxHeight))/this.density-1);
      const padX=Math.min(boxWidth/3,320/this.density,boxWidth*room/2);
      const padY=Math.min(boxHeight/2,900/this.density,boxHeight*room/2);
      const cssWidth=boxWidth+2*padX,cssHeight=boxHeight+2*padY;
      this.extent={width:cssWidth,height:cssHeight};
      origin=this.origin={x:view.x-padX/zoom,y:view.y-padY/zoom,zoom};
      if(!this.anchor || Math.abs(origin.x-this.anchor.x)*zoom>8192 ||
          Math.abs(origin.y-this.anchor.y)*zoom>8192)this.anchor={...origin};
      area={x:0,y:0,right:cssWidth,bottom:cssHeight};
    }else if(this.damage){
      const b=this.damage,k=origin.zoom;
      area={x:Math.max(0,Math.floor((b.x-origin.x)*k)-2),y:Math.max(0,Math.floor((b.y-origin.y)*k)-2),
        right:Math.min(this.extent.width,Math.ceil((b.right-origin.x)*k)+2),bottom:Math.min(this.extent.height,Math.ceil((b.bottom-origin.y)*k)+2)};
    }
    this.damage=undefined;
    if(!area || area.right<=area.x || area.bottom<=area.y)return;
    const density=this.density;
    this.visible=[];
    const old=new Set(this.layer.children);
    const dx=(origin.x-this.anchor!.x)*origin.zoom,dy=(origin.y-this.anchor!.y)*origin.zoom;
    const extent={x:dx*density,y:dy*density,right:(dx+this.extent.width)*density,bottom:(dy+this.extent.height)*density};
    scene.eachTile(this.anchor!,density,extent,(tile,x,y,w,h)=>{
      if(!tile)return;
      const canvas=tile.canvas as HTMLCanvasElement;
      if(!old.delete(canvas)){
        // Tile bounds are immutable world units. Rounded screen coordinates
        // belong to the raster output, not to the document's CSS transform.
        const b=tile.box;
        canvas.style.left=b.x+'px';canvas.style.top=b.y+'px';
        canvas.style.width=(b.right-b.x)+'px';canvas.style.height=(b.bottom-b.y)+'px';
        this.layer.append(canvas);
      }
      this.visible.push({canvas,x:x/density-dx,y:y/density-dy,w:w/density,h:h/density});
    },this.tileQuality);
    for(const canvas of old)canvas.remove();
    if(old.size)scene.trim?.(); // The compatibility renderer has its own eviction policy.
    this.lastPaint=area;this.revision++;
  }
  get active(){return this.host.hasAttribute('data-navigating');}
  // Keep native density when it fits. Quantizing 3x down to sqrt(8)
  // unnecessarily reduced sharpness even during a straight pan.
  private movingDensity(native:number,limit:number){
    return native<=limit ? native : 2**(Math.floor(Math.log2(limit)*2)/2);
  }
  needsRefinement(view:Camera){
    if(!this.origin)return true;
    const target=this.nativeDensity(this.dpr,this.width,this.height)*view.zoom;
    const actual=2**(Math.ceil(Math.log2(this.origin.zoom*this.density*this.tileQuality)*4)/4);
    return actual<target;
  }
  densityForZoomOut(){
    const limit=Math.min(4096/Math.max(this.width,this.height),Math.sqrt(4*1024*1024/(this.width*this.height)));
    const density=this.movingDensity(this.nativeDensity(this.dpr,this.width,this.height),limit);
    return 2**(Math.ceil(Math.log2(density)*4)/4);
  }
  private nativeDensity(dpr:number,width:number,height:number){
    return Math.min(dpr,4096/Math.max(width,height),Math.sqrt(6*1024*1024/(width*height)));
  }
  drawInk(ctx:CanvasRenderingContext2D,x:number,y:number,w:number,h:number){
    for(const tile of this.visible){
      if(tile.x<x+w && tile.x+tile.w>x && tile.y<y+h && tile.y+tile.h>y)
        ctx.drawImage(tile.canvas,tile.x-x,tile.y-y,tile.w,tile.h);
    }
  }
  present(scene:Scene,view:Camera,width:number,height:number,quality:number){
    this.prepare(scene,view,width,height,quality,false);
    const origin=this.origin!,scale=view.zoom/origin.zoom;
    const x=(origin.x-view.x)*view.zoom,y=(origin.y-view.y)*view.zoom;
    return {x,y,ratio:1/scale};
  }
  close(){this.cancelHandoff();this.layer.remove();this.layer.replaceChildren();this.visible=[];}
}
