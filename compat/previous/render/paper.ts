import {gpuWork,type GPUStats} from './gpu-work';
import { raster, rasterContext, type Raster } from './raster';
import { acquireDevice } from './device';
import shader from './paper.wgsl?raw';
import { pigment, nib, type Box, type Camera, type Stroke, type Point } from '../ink/ink';
import { openBrush } from './brush';
import type { Scene, Tile } from '../canvas/scene';

declare const GPUTextureUsage: {TEXTURE_BINDING:number; COPY_DST:number; RENDER_ATTACHMENT:number};
declare const GPUBufferUsage: {VERTEX:number; COPY_DST:number; UNIFORM:number};
export async function renderPaper(output:Raster,onLost:()=>void,detailed=false,completed?:(timing:GPUStats)=>void) {
  // Preserve the displayed pixels between frames. WebGPU swap-chain textures expire after presentation.
  const display=rasterContext(output);
  const work=raster();
  const surface=work.getContext('webgpu');
  if(!surface || !('configure' in surface))throw Error('WebGPU presentation unavailable');
  const context:GPUCanvasContext=surface;
  const {device,release}=await acquireDevice(onLost,detailed);
  const telemetry=detailed?gpuWork(device,true,completed!):undefined;
  const format=navigator.gpu.getPreferredCanvasFormat();
  const tiles=new Map<Tile,{texture:GPUTexture;group:GPUBindGroup;revision:number}>();
  let prepared:Box|undefined;
  let base:GPUTexture|undefined, mask:GPUTexture|undefined, tip:GPUTexture|undefined, group:GPUBindGroup|undefined;
  let vertices:GPUBuffer|undefined, params:GPUBuffer|undefined, blank:GPUTexture|undefined;
  let brush:ReturnType<typeof openBrush>|undefined;
  const close=()=>{
    for(const t of tiles.values())t.texture.destroy();
    brush?.close();tip?.destroy();tiles.clear();base?.destroy();mask?.destroy();blank?.destroy();vertices?.destroy();params?.destroy();
    telemetry?.close();context.unconfigure();release();
  };
  try {
    context.configure({device,format,alphaMode:'premultiplied'});
    const module=device.createShaderModule({code:shader});
    const [tilePipeline,inkPipeline,brushPipeline]=await Promise.all([
      device.createRenderPipelineAsync({layout:'auto',vertex:{module,entryPoint:'tileVertex',buffers:[{
        arrayStride:16,stepMode:'instance',attributes:[{shaderLocation:0,format:'float32x4',offset:0}]
      }]},fragment:{module,entryPoint:'tilePixel',targets:[{format}]},primitive:{topology:'triangle-strip'}}),
      device.createRenderPipelineAsync({layout:'auto',vertex:{module,entryPoint:'screenVertex'},
        fragment:{module,entryPoint:'inkPixel',targets:[{format}]}}),
      device.createRenderPipelineAsync({layout:'auto',vertex:{module,entryPoint:'contactVertex',buffers:[{
        arrayStride:80,stepMode:'instance',attributes:[0,1,2,3,4].map(i=>({shaderLocation:i,format:'float32x4',offset:i*16}))
      }]},fragment:{module,entryPoint:'contactPixel',targets:[{format:'r8unorm',blend:{
        color:{operation:'max',srcFactor:'one',dstFactor:'one'},alpha:{operation:'max',srcFactor:'one',dstFactor:'one'}
      }}]},primitive:{topology:'triangle-strip'}})
    ]);
    const texture=(w:number,h:number,format:GPUTextureFormat='rgba8unorm')=>device.createTexture({size:[w,h],format,
      usage:GPUTextureUsage.RENDER_ATTACHMENT|GPUTextureUsage.COPY_DST|GPUTextureUsage.TEXTURE_BINDING});
    const tileSampler=device.createSampler({magFilter:'linear',minFilter:'linear'});
    const tileGroup=(t:GPUTexture)=>device.createBindGroup({layout:tilePipeline.getBindGroupLayout(0),
      entries:[{binding:0,resource:tileSampler},{binding:1,resource:t.createView()}]});
    blank=texture(1,1);
    const empty=tileGroup(blank);
    params=device.createBuffer({size:80,usage:GPUBufferUsage.UNIFORM|GPUBufferUsage.COPY_DST});
    brush=openBrush(device,brushPipeline,params);

    // Keep tile pixels premultiplied through upload and hardware bilinear filtering.
    let uploads=0,hits=0,misses=0;
    function upload(target:GPUTexture,source:Raster,damage?:Box){
      const x=damage?.x??0,y=damage?.y??0;
      const width=(damage?.right??source.width)-x,height=(damage?.bottom??source.height)-y;
      if(detailed)uploads+=width*height*4;
      if(width && height)device.queue.copyExternalImageToTexture({source,origin:{x,y}},
        {texture:target,origin:{x,y},premultipliedAlpha:true},[width,height]);
    }
    function draw(scene:Scene,camera:Camera,dpr:number,w:number,h:number,dirty:Box|undefined,damage:Box,
      stroke:Stroke|undefined,predicted:Point[],reset:boolean) {
      if(output.width!==w || output.height!==h){
        output.width=w;output.height=h;damage={x:0,y:0,right:w,bottom:h};reset=true;
      }
      for(const [tile,cached] of tiles)if(tile.canvas.width===1){cached.texture.destroy();tiles.delete(tile);}
      // Committed tiles already have their final colors. Place them on the retained display without
      // uploading them to the GPU and copying the whole viewport back during a pan or zoom.
      if(!stroke){
        prepared=undefined;
        scene.paint(display,camera,dpr,damage,'low'); // Match the tile shader’s bilinear interpolation.
        return;
      }
      const x=Math.max(0,damage.x),y=Math.max(0,damage.y);
      const width=Math.min(w,damage.right)-x,height=Math.min(h,damage.bottom)-y;
      if(width<=0 || height<=0)return;
      if(dirty || reset)prepared=undefined;
      if(!base || base.width!==w || base.height!==h){
        base?.destroy();mask?.destroy();tip?.destroy();
        base=texture(w,h,format);mask=texture(w,h,'r8unorm');tip=texture(w,h,'r8unorm');
        group=device.createBindGroup({layout:inkPipeline.getBindGroupLayout(0),entries:[
          {binding:2,resource:base.createView()},{binding:3,resource:mask.createView()},{binding:4,resource:{buffer:params!}},
          {binding:5,resource:tip.createView()}]});
        reset=true;
      }
      uploads=hits=misses=0;
      const tracked=telemetry?.frame();
      const encoder=tracked?.encoder ?? device.createCommandEncoder();
      const passOf=(descriptor:GPURenderPassDescriptor,last=false)=>tracked?tracked.pass(descriptor,last):encoder.beginRenderPass(descriptor);
      // Adjacent pen samples normally share the same paper. Refresh the underlying tiles only
      // after a scene edit, a camera change, or when the nib leaves the prepared rectangle.
      if(!prepared || x<prepared.x || y<prepared.y || x+width>prepared.right || y+height>prepared.bottom){
        const block=128;
        prepared={x:Math.floor(x/block)*block,y:Math.floor(y/block)*block,
          right:Math.min(w,Math.ceil((x+width)/block)*block),bottom:Math.min(h,Math.ceil((y+height)/block)*block)};
        const region=prepared;
        const groups:GPUBindGroup[]=[],rects:number[]=[];
        const full=region.x===0 && region.y===0 && region.right===w && region.bottom===h;
        scene.eachTile(camera,dpr,region,(tile,x,y,width,height)=>{
          if(!tile && full)return;
          let binding=empty;
          if(tile){
            let cached=tiles.get(tile);
            if(!cached){
              const tex=texture(tile.canvas.width,tile.canvas.height);
              cached={texture:tex,revision:-1,group:tileGroup(tex)};tiles.set(tile,cached);
            }
            if(cached.revision!==tile.revision){
              misses++;
              const a=cached.revision>=0 && cached.revision+1===tile.revision ? tile.damage : undefined;
              upload(cached.texture,tile.canvas,a);
              cached.revision=tile.revision;
            }else hits++;
            binding=cached.group;
          }
          rects.push(x*2/w-1,1-y*2/h,width*2/w,-height*2/h);groups.push(binding);
        });
        const pass=passOf({colorAttachments:[{view:base.createView(),loadOp:full?'clear':'load',storeOp:'store',clearValue:[0,0,0,0]}]});
        if(groups.length){
          const bytes=rects.length*4;
          if(!vertices || vertices.size<bytes){vertices?.destroy();vertices=device.createBuffer({size:Math.max(256,bytes),usage:GPUBufferUsage.VERTEX|GPUBufferUsage.COPY_DST});}
          device.queue.writeBuffer(vertices,0,new Float32Array(rects));
          pass.setScissorRect(region.x,region.y,region.right-region.x,region.bottom-region.y);
          pass.setPipeline(tilePipeline);pass.setVertexBuffer(0,vertices);
          groups.forEach((g,i)=>{pass.setBindGroup(0,g);pass.draw(4,1,0,i);});
        }
        pass.end();
      }
      // Rounded allocations let adjacent pen samples reuse the same small presentation surface.
      const patchWidth=Math.min(w,Math.ceil(width/64)*64),patchHeight=Math.min(h,Math.ceil(height/64)*64);
      if(work.width!==patchWidth)work.width=patchWidth;
      if(work.height!==patchHeight)work.height=patchHeight;
      const target=context.getCurrentTexture();
      const tool={pencil:1,marker:2,eraser:3}[stroke.tool];
      const hex=pigment(stroke);
      const color=parseInt(hex.slice(1),16),k=camera.zoom*dpr;

      const values=new Float32Array([w,h,k,tool,((color>>16)&255)/255,((color>>8)&255)/255,(color&255)/255,0,
        x,y,0,0,0,0,0,0,0,0,0,0]);
      if(stroke.shape){
        const s=stroke.shape,n=nib(stroke.points[Math.floor(stroke.points.length/2)],stroke);
        values.set([(s.x-camera.x)*k,(s.y-camera.y)*k,s.rx*k,s.ry*k,Math.cos(s.angle),Math.sin(s.angle),
          Math.sqrt(n.a*n.b)*k,s.kind==='line'?1:s.kind==='circle'?2:3],12);
      }
      device.queue.writeBuffer(params!,0,values);
      brush!.draw(encoder,mask!,tip!,stroke,predicted,camera,dpr,reset);
      const pass=passOf({colorAttachments:[{view:target.createView(),loadOp:'clear',storeOp:'store',clearValue:[0,0,0,0]}]},true);
      pass.setScissorRect(0,0,width,height);
      pass.setPipeline(inkPipeline);pass.setBindGroup(0,group!);pass.draw(3);pass.end();
      if(tracked){
        let resident=0;
        for(const t of [blank,base,mask,tip])if(t)resident+=t.width*t.height*(t.format==='r8unorm'?1:4);
        for(const {texture:t} of tiles.values())resident+=t.width*t.height*4;
        tracked.submit({pending:telemetry!.pending+1,uploads,resident,hits,misses});
      }else device.queue.submit([encoder.finish()]);
      display.clearRect(x,y,width,height);
      display.drawImage(work,0,0,width,height,x,y,width,height);
    }
    return {draw,close};
  }catch(error){close();throw error;}
}
