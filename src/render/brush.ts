import type { gpuWork } from './gpu-work';
import { inkPoints, nib, support, type Camera, type Point, type Stroke } from '../ink/ink';

declare const GPUBufferUsage:{VERTEX:number;COPY_DST:number};
// One instance joins two actual contact ellipses. Coordinates are camera-relative before conversion to f32.
export function brushGeometry(stroke:Stroke, points:Iterable<Point>, camera:Camera, dpr:number) {
  const vertices:number[]=[], k=camera.zoom*dpr;
  let previous:Point|undefined,oldNib:ReturnType<typeof nib>|undefined;
  for(const p of points){
    const n=nib(p,stroke),cx=(p.x-camera.x)*k,cy=(p.y-camera.y)*k;
    const cos=Math.cos(n.angle),sin=Math.sin(n.angle);
    let ax=cx,ay=cy,bx=cx,by=cy,ex=cx,ey=cy,fx=cx,fy=cy,joined=0;
    if(previous && oldNib){
      const dx=p.x-previous.x,dy=p.y-previous.y,len=Math.hypot(dx,dy);
      if(len){
        const l=support(oldNib,-dy/len,dx/len),r=support(n,-dy/len,dx/len);
        const x=(previous.x-camera.x)*k,y=(previous.y-camera.y)*k;
        ax=x+l.x*k;ay=y+l.y*k;bx=x-l.x*k;by=y-l.y*k;
        ex=cx-r.x*k;ey=cy-r.y*k;fx=cx+r.x*k;fy=cy+r.y*k;joined=1;
      }
    }
    const rx=k*Math.hypot(n.a*cos,n.b*sin),ry=k*Math.hypot(n.a*sin,n.b*cos);
    vertices.push(Math.min(ax,bx,ex,fx,cx-rx)-1,Math.min(ay,by,ey,fy,cy-ry)-1,
      Math.max(ax,bx,ex,fx,cx+rx)+1,Math.max(ay,by,ey,fy,cy+ry)+1,
      cx,cy,n.a*k,n.b*k,cos,sin,joined,0,ax,ay,bx,by,ex,ey,fx,fy);
    previous=p;oldNib=n;
  }
  return new Float32Array(vertices);
}
type Frame=ReturnType<ReturnType<typeof gpuWork>['frame']>;
export function openBrush(device:GPUDevice,pipeline:GPURenderPipeline,params:GPUBuffer) {
  const uniform=device.createBindGroup({layout:pipeline.getBindGroupLayout(0),entries:[{binding:4,resource:{buffer:params}}]});
  const views=new WeakMap<GPUTexture,GPUTextureView>();
  let buffers:(GPUBuffer|undefined)[]=[];
  function paint(frame:Frame,target:GPUTexture,slot:number,clear:boolean,geometry:Float32Array<ArrayBuffer>){
    if(!clear && !geometry.length)return;
    let view=views.get(target);
    if(!view)views.set(target,view=target.createView());
    const pass=frame.pass({colorAttachments:[{view,loadOp:clear?'clear':'load',storeOp:'store',clearValue:[0,0,0,0]}]});
    if(geometry.length){
      let buffer=buffers[slot];
      if(!buffer || buffer.size<geometry.byteLength){
        buffer?.destroy();buffers[slot]=buffer=device.createBuffer({size:2**Math.ceil(Math.log2(Math.max(2048,geometry.byteLength))),usage:GPUBufferUsage.VERTEX|GPUBufferUsage.COPY_DST});
      }
      device.queue.writeBuffer(buffer,0,geometry);pass.setPipeline(pipeline);pass.setBindGroup(0,uniform);
      pass.setVertexBuffer(0,buffer);pass.draw(4,geometry.length/20);
    }
    pass.end();
  }
  let last:Stroke|undefined,rendered=0,hadPreview=false;
  const empty=new Float32Array(0);
  return {
    draw(frame:Frame,mask:GPUTexture,tip:GPUTexture,s:Stroke|undefined,
      predicted:Point[],camera:Camera,dpr:number,reset:boolean){
      const fresh=reset || last!==s;
      if(fresh)rendered=0;
      last=s;
      if(!s || s.shape)return;
      const stable=s.stabilizeZoom?Math.max(1,s.points.length-1):s.points.length;
      const confirmed=stable>rendered?brushGeometry(s,inkPoints(s,Math.max(0,rendered-1),stable),camera,dpr):empty;
      paint(frame,mask,0,fresh,confirmed);rendered=stable;
      const preview=stable<s.points.length || predicted.length
        ? brushGeometry(s,[...inkPoints(s,stable-1),...predicted],camera,dpr):empty;
      if(fresh || hadPreview || preview.length)paint(frame,tip,1,true,preview);
      hadPreview=preview.length>0;
    },
    close(){for(const buffer of buffers)buffer?.destroy();buffers=[];}
  };
}
