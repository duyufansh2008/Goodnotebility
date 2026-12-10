import { acquireDevice } from './device';
import shader from './paper.wgsl?raw';
import type { Box, Camera, Stroke } from '../ink';
import type { Scene, Tile } from '../scene';

declare const GPUTextureUsage: {TEXTURE_BINDING:number; COPY_DST:number; RENDER_ATTACHMENT:number};
declare const GPUBufferUsage: {VERTEX:number; COPY_DST:number; UNIFORM:number};
type Patch = {source:HTMLCanvasElement; x:number; y:number; area:Box};
export async function openPaper(onLost:()=>void) {
  // The bitmap retains the presented image so glass can sample it even after the GPU swaps buffers.
  const canvas=document.createElement('canvas');
  const display=canvas.getContext('bitmaprenderer');
  const work=new OffscreenCanvas(1,1), surface=work.getContext('webgpu');
  if(!display || !surface || !('configure' in surface))throw Error('WebGPU presentation unavailable');
  const context:GPUCanvasContext=surface;
  canvas.className='gpu-paper';canvas.setAttribute('aria-hidden','true');
  const {device,release}=await acquireDevice(onLost);
  const format=navigator.gpu.getPreferredCanvasFormat();
  const tiles=new Map<Tile,{texture:GPUTexture;group:GPUBindGroup;revision:number}>();
  let base:GPUTexture|undefined, mask:GPUTexture|undefined, group:GPUBindGroup|undefined;
  let vertices:GPUBuffer|undefined, params:GPUBuffer|undefined, blank:GPUTexture|undefined;
  const close=()=>{
    for(const t of tiles.values())t.texture.destroy();
    tiles.clear();base?.destroy();mask?.destroy();blank?.destroy();vertices?.destroy();params?.destroy();
    context.unconfigure();canvas.remove();release();
  };
  try {
    context.configure({device,format,alphaMode:'premultiplied'});
    const module=device.createShaderModule({code:shader});
    const [tilePipeline,inkPipeline]=await Promise.all([
      device.createRenderPipelineAsync({layout:'auto',vertex:{module,entryPoint:'tileVertex',buffers:[{
        arrayStride:16,stepMode:'instance',attributes:[{shaderLocation:0,format:'float32x4',offset:0}]
      }]},fragment:{module,entryPoint:'tilePixel',targets:[{format:'rgba8unorm'}]},primitive:{topology:'triangle-strip'}}),
      device.createRenderPipelineAsync({layout:'auto',vertex:{module,entryPoint:'screenVertex'},
        fragment:{module,entryPoint:'inkPixel',targets:[{format}]}})
    ]);
    const texture=(w:number,h:number)=>device.createTexture({size:[w,h],format:'rgba8unorm',
      usage:GPUTextureUsage.RENDER_ATTACHMENT|GPUTextureUsage.COPY_DST|GPUTextureUsage.TEXTURE_BINDING});
    const sampler=device.createSampler({magFilter:'linear',minFilter:'linear'});
    const tileGroup=(t:GPUTexture)=>device.createBindGroup({layout:tilePipeline.getBindGroupLayout(0),
      entries:[{binding:0,resource:sampler},{binding:1,resource:t.createView()}]});
    blank=texture(1,1);
    const empty=tileGroup(blank);
    params=device.createBuffer({size:16,usage:GPUBufferUsage.UNIFORM|GPUBufferUsage.COPY_DST});
    let activeId:string|undefined;
    function clear(encoder:GPUCommandEncoder,texture:GPUTexture) {
      encoder.beginRenderPass({colorAttachments:[{view:texture.createView(),loadOp:'clear',storeOp:'store',clearValue:[0,0,0,0]}]}).end();
    }
    function draw(scene:Scene,camera:Camera,dpr:number,w:number,h:number,dirty:Box|undefined,
      stroke:Stroke|undefined,patch:Patch|undefined) {
      if(!base || w!==work.width || h!==work.height){
        base?.destroy();mask?.destroy();base=texture(w,h);mask=texture(w,h);
        group=device.createBindGroup({layout:inkPipeline.getBindGroupLayout(0),entries:[
          {binding:2,resource:base.createView()},{binding:3,resource:mask.createView()},{binding:4,resource:{buffer:params!}}]});
        canvas.width=work.width=w;canvas.height=work.height=h;dirty={x:0,y:0,right:w,bottom:h};activeId=undefined;
      }
      if(stroke && activeId!==stroke.id){
        const reset=device.createCommandEncoder();clear(reset,mask!);device.queue.submit([reset.finish()]);
      }
      activeId=stroke?.id;
      if(patch){
        const {area,source,x,y}=patch;
        device.queue.copyExternalImageToTexture({source,origin:[x,y]},
          {texture:mask!,origin:[area.x,area.y],premultipliedAlpha:true},[area.right-area.x,area.bottom-area.y]);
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
              device.queue.copyExternalImageToTexture({source:tile.canvas},{texture:cached.texture,premultipliedAlpha:true},
                [tile.canvas.width,tile.canvas.height]);cached.revision=tile.revision;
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
      const tool=stroke ? {pencil:1,marker:2,eraser:3}[stroke.tool] : 0;
      device.queue.writeBuffer(params!,0,new Uint32Array([tool]));
      const pass=encoder.beginRenderPass({colorAttachments:[{view:context!.getCurrentTexture().createView(),loadOp:'clear',storeOp:'store',clearValue:[0,0,0,0]}]});
      pass.setPipeline(inkPipeline);pass.setBindGroup(0,group!);pass.draw(3);pass.end();
      device.queue.submit([encoder.finish()]);
      const image=work.transferToImageBitmap();
      try{display!.transferFromImageBitmap(image);}finally{image.close();}
      // Scene evicts and releases each underlying tile as soon as it leaves its bounded LRU.
      if(dirty)for(const [tile,cached] of tiles)if(tile.canvas.width===1){cached.texture.destroy();tiles.delete(tile);}
    }
    return {canvas,draw,close};
  }catch(error){close();throw error;}
}
