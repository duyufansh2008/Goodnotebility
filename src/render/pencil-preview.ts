import { bounds,drawStroke,inkPath,inkPoints,overlap,pigment,union,type Box,type Camera,type Point,type Stroke } from '../ink';

// The interaction canvas owns opaque pencil ink until the paper worker presents the committed
// stroke. The revisable tip has its own small canvas; settled points are appended once.
function extent(needed:number,held:number){
  return held>=needed && held<=Math.max(128,needed*2) ? held : Math.ceil(needed/64)*64;
}

export class PencilPreview {
  sequence=0;
  private active?:Stroke;
  private stable=0;
  private tip?:Box;
  readonly tipCanvas=document.createElement('canvas');
  private finished:{stroke:Stroke;sequence:number}[]=[];
  private area?:Box;
  private acknowledged=0;
  private frame=0;
  constructor(private canvas:HTMLCanvasElement){
    this.tipCanvas.className='pencil-tip';this.tipCanvas.hidden=true;
    this.tipCanvas.dataset.renderer='canvas2d';
    this.tipCanvas.setAttribute('aria-hidden','true');canvas.after(this.tipCanvas);
  }
  dispose(){this.reset();this.tipCanvas.remove();}
  private pixels(b:Box,c:Camera,k:number):Box{
    return {x:Math.max(0,Math.floor((b.x-c.x)*k)-1),y:Math.max(0,Math.floor((b.y-c.y)*k)-1),
      right:Math.min(this.canvas.width,Math.ceil((b.right-c.x)*k)+1),bottom:Math.min(this.canvas.height,Math.ceil((b.bottom-c.y)*k)+1)};
  }
  draw(s:Stroke,future:Point[],c:Camera,ratio:number,ending=false){
    const ctx=this.canvas.getContext('2d')!,k=c.zoom*ratio;
    let damage=this.tip;
    this.tip=undefined;
    this.active=s;
    const stable=ending || !s.stabilizeZoom?s.points.length:Math.max(1,s.points.length-1);
    const ink=(target:CanvasRenderingContext2D,points:Point[],x=0,y=0)=>{
      target.save();target.setTransform(k,0,0,k,-c.x*k-x,-c.y*k-y);
      target.fillStyle=pigment(target,'pencil',s.color);target.fill(inkPath(s,points));target.restore();
    };
    if(stable>this.stable){
      const points=[...inkPoints(s,Math.max(0,this.stable-1),stable)];
      ink(ctx,points);damage=union(damage,this.pixels(bounds(points,s.size),c,k));this.stable=stable;
    }
    if(!ending && (stable<s.points.length || future.length)){
      const points=[...inkPoints(s,stable-1),...future],b=this.pixels(bounds(points,s.size),c,k);
      const w=b.right-b.x,h=b.bottom-b.y;
      if(w>0 && h>0){
        // Reuse a small backing store when pressure or prediction changes
        // by a few pixels. Release outliers after a large zoom or jump.
        const tip=this.tipCanvas;
        const sw=extent(w,tip.width),sh=extent(h,tip.height);
        if(tip.width!==sw)tip.width=sw;
        if(tip.height!==sh)tip.height=sh;
        const surface=tip.getContext('2d')!;
        surface.clearRect(0,0,sw,sh);ink(surface,points,b.x,b.y);
        tip.style.width=sw/ratio+'px';tip.style.height=sh/ratio+'px';
        tip.style.transform='translate('+b.x/ratio+'px,'+b.y/ratio+'px)';
        this.tip=b;damage=union(damage,b);tip.hidden=false;
      }
    }
    if(!this.tip)this.tipCanvas.hidden=true;
    if(damage)this.area=union(this.area,damage);
    if(!this.canvas.hasAttribute('data-pencil-preview'))this.canvas.dataset.pencilPreview='';
    return damage;
  }
  paintPatch(ctx:CanvasRenderingContext2D,x:number,y:number,w:number,h:number,sx:number,sy:number){
    const sample={x:x*sx,y:y*sy,right:(x+w)*sx,bottom:(y+h)*sy};
    if(!this.area || !overlap(this.area,sample))return;
    ctx.drawImage(this.canvas,x*sx,y*sy,w*sx,h*sy,0,0,w,h);
    if(this.tip && overlap(this.tip,sample))ctx.drawImage(this.tipCanvas,this.tip.x/sx-x,this.tip.y/sy-y,this.tipCanvas.width/sx,this.tipCanvas.height/sy);
  }
  finish(s:Stroke,c:Camera,ratio:number){
    if(this.active!==s)return;
    this.draw(s,[],c,ratio,true);
    this.finished.push({stroke:s,sequence:++this.sequence});this.active=undefined;this.stable=0;
  }
  private clearPixels(){
    const b=this.area;
    if(b)this.canvas.getContext('2d')!.clearRect(b.x,b.y,b.right-b.x,b.bottom-b.y);
    this.area=this.tip=undefined;this.tipCanvas.hidden=true;this.stable=0;
  }
  presented(sequence:number,c:Camera,ratio:number,future:()=>Point[],ready=false){
    if(!this.finished.length || this.finished[0].sequence>sequence)return;
    this.acknowledged=Math.max(this.acknowledged,sequence);
    if(this.frame)return;
    const clear=()=>{
        this.frame=0;this.clearPixels();
        this.finished=this.finished.filter(s=>s.sequence>this.acknowledged);
        const ctx=this.canvas.getContext('2d')!,k=c.zoom*ratio;
        for(const {stroke} of this.finished){
          ctx.save();ctx.setTransform(k,0,0,k,-c.x*k,-c.y*k);drawStroke(ctx,stroke);ctx.restore();
          this.area=union(this.area,this.pixels(bounds(stroke.points,stroke.size),c,k));
        }
        if(this.active)this.draw(this.active,future(),c,ratio);
        else if(!this.finished.length)delete this.canvas.dataset.pencilPreview;
    };
    if(ready)clear();
    else this.frame=requestAnimationFrame(()=>{this.frame=requestAnimationFrame(clear);});
  }
  reset(){
    cancelAnimationFrame(this.frame);this.frame=0;this.clearPixels();this.finished=[];this.active=undefined;
    delete this.canvas.dataset.pencilPreview;
  }
}
