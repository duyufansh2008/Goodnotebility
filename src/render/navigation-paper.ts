import { union, type Box, type Camera } from '../ink';
import type { Scene } from '../scene';

// A bounded raster of the world around the viewport, shared by the compositor and the glass lenses.
export class NavigationPaper {
  readonly canvas=document.createElement('canvas');
  origin?:Camera;
  revision=0;
  lastPaint?:Box;
  private damage?:Box;
  ratio=1;
  private width=0;
  private height=0;

  constructor(){
    this.canvas.className='navigation-paper';
    this.canvas.setAttribute('aria-hidden','true');
  }
  invalidate(area:Box){this.damage=union(this.damage,area);}

  prepare(scene:Scene,view:Camera,width:number,height:number){
    const {canvas}=this;
    let origin=this.origin;
    const scale=origin?view.zoom/origin.zoom:1;
    const left=origin?(view.x-origin.x)*origin.zoom:0,top=origin?(view.y-origin.y)*origin.zoom:0;
    let area:Box|undefined;
    if(!origin || this.width!==width || this.height!==height || scale<.8 || scale>1.35 || left<0 || top<0 ||
       (left+width/scale)*this.ratio>canvas.width || (top+height/scale)*this.ratio>canvas.height){
      this.width=width;this.height=height;
      const padX=Math.ceil(width/3),padY=Math.ceil(height/2);
      const cssWidth=width+2*padX,cssHeight=height+2*padY;
      this.ratio=Math.min(window.devicePixelRatio || 1,1.5,4096/Math.max(cssWidth,cssHeight),
        Math.sqrt(4*1024*1024/(cssWidth*cssHeight)));
      const w=Math.ceil(cssWidth*this.ratio),h=Math.ceil(cssHeight*this.ratio);
      if(canvas.width!==w)canvas.width=w;
      if(canvas.height!==h)canvas.height=h;
      canvas.style.width=w/this.ratio+'px';canvas.style.height=h/this.ratio+'px';
      origin=this.origin={x:view.x-padX/view.zoom,y:view.y-padY/view.zoom,zoom:view.zoom};
      area={x:0,y:0,right:w,bottom:h};
    }else if(this.damage){
      const b=this.damage,k=origin.zoom*this.ratio;
      area={x:Math.max(0,Math.floor((b.x-origin.x)*k)-2),y:Math.max(0,Math.floor((b.y-origin.y)*k)-2),
        right:Math.min(canvas.width,Math.ceil((b.right-origin.x)*k)+2),bottom:Math.min(canvas.height,Math.ceil((b.bottom-origin.y)*k)+2)};
    }
    if(area && area.right>area.x && area.bottom>area.y){
      scene.paint(canvas.getContext('2d',{willReadFrequently:true})!,origin,this.ratio,area);
      this.lastPaint=area;this.revision++;
    }
    this.damage=undefined;
  }

  present(scene:Scene,view:Camera,width:number,height:number){
    this.prepare(scene,view,width,height);
    const origin=this.origin!,scale=view.zoom/origin.zoom;
    const x=(origin.x-view.x)*view.zoom,y=(origin.y-view.y)*view.zoom;
    this.canvas.style.transform='translate3d('+x+'px,'+y+'px,0) scale('+scale+')';
    return {x,y,ratio:this.ratio/scale};
  }
  close(){this.canvas.remove();this.canvas.width=this.canvas.height=1;}
}
