import { rasterContext, type Raster } from './raster';
import { acquireDevice } from './device';
import shader from './paper.wgsl?raw';
import { graphitePixels, nib, type Box, type Camera, type Stroke, type Point } from '../ink';
import { openBrush } from './brush';
import type { Scene, Tile } from '../scene';

declare const GPUTextureUsage: {TEXTURE_BINDING:number; COPY_SRC:number; COPY_DST:number; RENDER_ATTACHMENT:number};
declare const GPUBufferUsage: {VERTEX:number; COPY_DST:number; UNIFORM:number};
export async function renderPaper(work:Raster,onLost:()=>void) {
  const surface=work.getContext('webgpu');
  if(!surface || !('configure' in surface))throw Error('WebGPU presentation unavailable');
  const context:GPUCanvasContext=surface;
  const {device,release}=await acquireDevice(onLost);
  const format=navigator.gpu.getPreferredCanvasFormat();
  const tiles=new Map<Tile,{texture:GPUTexture;group:GPUBindGroup;revision:number}>();
  let composed:GPUTexture|undefined,lastStroke:Stroke|undefined;
  let base:GPUTexture|undefined, mask:GPUTexture|undefined, tip:GPUTexture|undefined, group:GPUBindGroup|undefined;
  let vertices:GPUBuffer|undefined, params:GPUBuffer|undefined, blank:GPUTexture|undefined;
  let brush:ReturnType<typeof openBrush>|undefined,grain:GPUTexture|undefined;
  const close=()=>{
    for(const t of tiles.values())t.texture.destroy();
    composed?.destroy();brush?.close();tip?.destroy();grain?.destroy();tiles.clear();base?.destroy();mask?.destroy();blank?.destroy();vertices?.destroy();params?.destroy();
    context.unconfigure();release();
  };
  try {
    context.configure({device,format,alphaMode:'premultiplied',usage:GPUTextureUsage.RENDER_ATTACHMENT|GPUTextureUsage.COPY_DST});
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
    const texture=(w:number,h:number,format:GPUTextureFormat='rgba8unorm',extraUsage=0)=>device.createTexture({size:[w,h],format,
      usage:extraUsage|GPUTextureUsage.RENDER_ATTACHMENT|GPUTextureUsage.COPY_DST|GPUTextureUsage.TEXTURE_BINDING});
    const tileGroup=(t:GPUTexture)=>device.createBindGroup({layout:tilePipeline.getBindGroupLayout(0),
      entries:[{binding:1,resource:t.createView()}]});
    blank=texture(1,1);
    const empty=tileGroup(blank);
    params=device.createBuffer({size:80,usage:GPUBufferUsage.UNIFORM|GPUBufferUsage.COPY_DST});
    brush=openBrush(device,brushPipeline,params);
    grain=texture(32,32);
    const repeat=device.createSampler({addressModeU:'repeat',addressModeV:'repeat',magFilter:'linear',minFilter:'linear'});
    let graphiteColor='';
    // Queue CPU-backed tile rows without an external-image compositor fence.
    function upload(target:GPUTexture,source:Raster,sx:number,sy:number,dx:number,dy:number,w:number,h:number) {
      const pixels=rasterContext(source,true).getImageData(sx,sy,w,h).data;
      device.queue.writeTexture({texture:target,origin:[dx,dy]},pixels,{bytesPerRow:w*4},[w,h]);
    }
    function draw(scene:Scene,camera:Camera,dpr:number,w:number,h:number,dirty:Box|undefined,damage:Box,
      stroke:Stroke|undefined,predicted:Point[],reset:boolean) {
      if(!base || w!==work.width || h!==work.height){
        base?.destroy();mask?.destroy();tip?.destroy();base=texture(w,h,format,GPUTextureUsage.COPY_SRC);composed?.destroy();composed=undefined;mask=texture(w,h,'r8unorm');tip=texture(w,h,'r8unorm');
        group=device.createBindGroup({layout:inkPipeline.getBindGroupLayout(0),entries:[
          {binding:2,resource:base.createView()},{binding:3,resource:mask.createView()},{binding:4,resource:{buffer:params!}},
          {binding:5,resource:tip.createView()},{binding:6,resource:grain!.createView()},{binding:7,resource:repeat}]});
        work.width=w;work.height=h;dirty={x:0,y:0,right:w,bottom:h};reset=true;
      }
      const encoder=device.createCommandEncoder();
      if(dirty && dirty.right>dirty.x && dirty.bottom>dirty.y){
        const groups:GPUBindGroup[]=[],rects:number[]=[];
        const full=dirty.x===0 && dirty.y===0 && dirty.right===w && dirty.bottom===h;
        scene.eachTile(camera,dpr,dirty,(tile,x,y,width,height)=>{
          if(!tile && full)return;
          let binding=empty;
          if(tile){
            let cached=tiles.get(tile);
            if(!cached){
              const tex=texture(tile.canvas.width,tile.canvas.height);
              cached={texture:tex,revision:-1,group:tileGroup(tex)};tiles.set(tile,cached);
            }
            if(cached.revision!==tile.revision){
              const a=cached.revision>=0 && cached.revision+1===tile.revision ? tile.damage : undefined;
              if(a)upload(cached.texture,tile.canvas,a.x,a.y,a.x,a.y,a.right-a.x,a.bottom-a.y);
              else upload(cached.texture,tile.canvas,0,0,0,0,tile.canvas.width,tile.canvas.height);
              cached.revision=tile.revision;
            }
            binding=cached.group;
          }
          rects.push(x*2/w-1,1-y*2/h,width*2/w,-height*2/h);groups.push(binding);
        });
        const pass=encoder.beginRenderPass({colorAttachments:[{view:base.createView(),loadOp:full?'clear':'load',storeOp:'store',clearValue:[0,0,0,0]}]});
        if(groups.length){
          const bytes=rects.length*4;
          if(!vertices || vertices.size<bytes){vertices?.destroy();vertices=device.createBuffer({size:Math.max(256,bytes),usage:GPUBufferUsage.VERTEX|GPUBufferUsage.COPY_DST});}
          device.queue.writeBuffer(vertices,0,new Float32Array(rects));
          pass.setScissorRect(dirty.x,dirty.y,dirty.right-dirty.x,dirty.bottom-dirty.y);
          pass.setPipeline(tilePipeline);pass.setVertexBuffer(0,vertices);
          groups.forEach((g,i)=>{pass.setBindGroup(0,g);pass.draw(4,1,0,i);});
        }
        pass.end();
      }
      if(stroke){
        composed??=texture(w,h,format,GPUTextureUsage.COPY_SRC);
        // Only the moving tip is shaded. Keep the rest of the presented stroke on the GPU.
        if(reset || lastStroke!==stroke)encoder.copyTextureToTexture({texture:base},{texture:composed},[w,h]);
        const tool={pencil:1,marker:2,eraser:3}[stroke.tool];
        const hex=stroke.color ?? (tool===2?'#f1d53c':'#282828');
        const color=parseInt(hex.slice(1),16),k=camera.zoom*dpr;
        if(tool===1 && graphiteColor!==hex){
          device.queue.writeTexture({texture:grain!},graphitePixels(hex),{bytesPerRow:128},[32,32]);graphiteColor=hex;
        }
        const values=new Float32Array([w,h,k,tool,((color>>16)&255)/255,((color>>8)&255)/255,(color&255)/255,0,
          camera.x%32,camera.y%32,0,0,0,0,0,0,0,0,0,0]);
        if(stroke.shape){
          const s=stroke.shape,n=nib(stroke.points[Math.floor(stroke.points.length/2)],stroke);
          values.set([(s.x-camera.x)*k,(s.y-camera.y)*k,s.rx*k,s.ry*k,Math.cos(s.angle),Math.sin(s.angle),
            Math.sqrt(n.a*n.b)*k,s.kind==='line'?1:s.kind==='circle'?2:3],12);
        }
        device.queue.writeBuffer(params!,0,values);
        brush!.draw(encoder,mask!,tip!,stroke,predicted,camera,dpr,reset);
        const pass=encoder.beginRenderPass({colorAttachments:[{view:composed.createView(),loadOp:'load',storeOp:'store'}]});
        pass.setScissorRect(Math.min(w,damage.x),Math.min(h,damage.y),Math.max(0,damage.right-damage.x),Math.max(0,damage.bottom-damage.y));
        pass.setPipeline(inkPipeline);pass.setBindGroup(0,group!);pass.draw(3);pass.end();
      }
      lastStroke=stroke;
      encoder.copyTextureToTexture({texture:stroke?composed!:base},{texture:context.getCurrentTexture()},[w,h]);
      device.queue.submit([encoder.finish()]);
      // Scene evicts and releases each underlying tile as soon as it leaves its bounded LRU.
      if(dirty)for(const [tile,cached] of tiles)if(tile.canvas.width===1){cached.texture.destroy();tiles.delete(tile);}
    }
    return {draw,close};
  }catch(error){close();throw error;}
}
