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
  private tileQuality=1;
  get opticalQuality(){return Math.max(.875,this.tileQuality);}
  origin?:Camera;
  revision=0;
  lastPaint?:Box;

  constructor(){
    this.layer.className='navigation-paper';this.layer.setAttribute('aria-hidden','true');
  }
  invalidate(area:Box){this.damage=union(this.damage,area);}
  prepare(scene:Scene,view:Camera,width:number,height:number,quality=1,settled=true){
    const dpr=window.devicePixelRatio||1;
    let origin=this.origin;
    const scale=origin?view.zoom/origin.zoom:1;
    const left=origin?(view.x-origin.x)*origin.zoom:0,top=origin?(view.y-origin.y)*origin.zoom:0;
    let area:Box|undefined;
    // Bound the visible native tile set on large displays.
    const density=Math.min(dpr,4096/Math.max(width,height),Math.sqrt(6*1024*1024/(width*height)));
    if(!origin || (settled && this.tileQuality!==quality) || this.width!==width || this.height!==height || this.dpr!==dpr ||
       scale<.84 || scale>1.12 || left<0 || top<0 ||
       left+width/scale>this.extent.width || top+height/scale>this.extent.height){
      // Keep the existing scale until rebasing, then fit newly visible tiles to the available budget.
      this.tileQuality=quality;
      this.width=width;this.height=height;this.dpr=dpr;
      const room=Math.max(0,Math.sqrt(9*1024*1024/(width*height))/density-1);
      const padX=Math.min(width/3,320/density,width*room/2),padY=Math.min(height/2,900/density,height*room/2);
      const cssWidth=width+2*padX,cssHeight=height+2*padY;
      this.extent={width:cssWidth,height:cssHeight};
      origin=this.origin={x:view.x-padX/view.zoom,y:view.y-padY/view.zoom,zoom:view.zoom};
      if(!this.anchor || origin.zoom!==this.anchor.zoom || Math.abs(origin.x-this.anchor.x)*origin.zoom>8192 ||
          Math.abs(origin.y-this.anchor.y)*origin.zoom>8192)this.anchor={...origin};
      this.layer.style.width=cssWidth+'px';this.layer.style.height=cssHeight+'px';
      area={x:0,y:0,right:cssWidth,bottom:cssHeight};
    }else if(this.damage){
      const b=this.damage,k=origin.zoom;
      area={x:Math.max(0,Math.floor((b.x-origin.x)*k)-2),y:Math.max(0,Math.floor((b.y-origin.y)*k)-2),
        right:Math.min(this.extent.width,Math.ceil((b.right-origin.x)*k)+2),bottom:Math.min(this.extent.height,Math.ceil((b.bottom-origin.y)*k)+2)};
    }
    this.damage=undefined;
    if(!area || area.right<=area.x || area.bottom<=area.y)return;
    this.visible=[];
    const old=new Set(this.layer.children);
    const dx=(origin.x-this.anchor!.x)*origin.zoom,dy=(origin.y-this.anchor!.y)*origin.zoom;
    const extent={x:dx*density,y:dy*density,right:(dx+this.extent.width)*density,bottom:(dy+this.extent.height)*density};
    scene.eachTile(this.anchor!,density,extent,(tile,x,y,w,h)=>{
      if(!tile)return;
      const canvas=tile.canvas as HTMLCanvasElement;
      if(!old.delete(canvas))this.layer.append(canvas);
      // Anchor tile edges to a stable device-pixel grid across viewport changes.
      canvas.style.left=x/density+'px';canvas.style.top=y/density+'px';
      canvas.style.width=w/density+'px';canvas.style.height=h/density+'px';
      this.visible.push({canvas,x:x/density-dx,y:y/density-dy,w:w/density,h:h/density});
    },this.tileQuality);
    for(const canvas of old)canvas.remove();
    this.lastPaint=area;this.revision++;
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
    this.position(view);
    return {x,y,ratio:1/scale};
  }
  position(view:Camera){
    const anchor=this.anchor;
    if(anchor)this.layer.style.transform='translate3d('+(anchor.x-view.x)*view.zoom+'px,'+
      (anchor.y-view.y)*view.zoom+'px,0) scale('+view.zoom/anchor.zoom+')';
  }
  close(){this.layer.remove();this.layer.replaceChildren();this.visible=[];}
}
