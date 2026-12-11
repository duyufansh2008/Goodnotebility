import type {Camera} from '../ink';
import type {Scene} from '../scene';

// Keep an overscanned world region in one texture. Pans inside it only change
// the compositor transform. Refill from the scene's tile cache before exposing an edge.
export class NavigationPaper {
  readonly canvas=document.createElement('canvas');
  private origin?:Camera;
  private cssWidth=0;
  private cssHeight=0;

  constructor(){
    this.canvas.className='navigation-paper';
    this.canvas.setAttribute('aria-hidden','true');
  }
  invalidate(){this.origin=undefined;}

  present(scene:Scene,view:Camera,width:number,height:number){
    let origin=this.origin;
    const scale=origin?view.zoom/origin.zoom:1;
    const left=origin?(view.x-origin.x)*origin.zoom:0,top=origin?(view.y-origin.y)*origin.zoom:0;
    if(!origin || scale<.8 || scale>1.35 || left<0 || top<0 ||
       left+width/scale>this.cssWidth || top+height/scale>this.cssHeight){
      // Leave room on all sides for reversals and cap the extra backing store on mobile.
      const padX=Math.ceil(width/3),padY=Math.ceil(height/2);
      this.cssWidth=width+2*padX;this.cssHeight=height+2*padY;
      const ratio=Math.min(window.devicePixelRatio || 1,1.5,4096/Math.max(this.cssWidth,this.cssHeight),
        Math.sqrt(4*1024*1024/(this.cssWidth*this.cssHeight)));
      const w=Math.ceil(this.cssWidth*ratio),h=Math.ceil(this.cssHeight*ratio);
      if(this.canvas.width!==w)this.canvas.width=w;
      if(this.canvas.height!==h)this.canvas.height=h;
      this.canvas.style.width=w/ratio+'px';this.canvas.style.height=h/ratio+'px';
      origin=this.origin={x:view.x-padX/view.zoom,y:view.y-padY/view.zoom,zoom:view.zoom};
      scene.paint(this.canvas.getContext('2d')!,origin,ratio,{x:0,y:0,right:w,bottom:h});
    }
    const x=(origin.x-view.x)*view.zoom,y=(origin.y-view.y)*view.zoom;
    this.canvas.style.transform='translate3d('+x+'px,'+y+'px,0) scale('+view.zoom/origin.zoom+')';
  }

  close(){this.canvas.remove();this.canvas.width=this.canvas.height=1;}
}
