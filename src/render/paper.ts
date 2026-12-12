import { cacheBudget } from './cache-budget';
import { raster, rasterContext, type Raster } from './raster';
import { gpuWork, type GPUStats } from './gpu-work';
import { acquireDevice } from './device';
import shader from './paper.wgsl?raw';
import { graphitePixels, nib, type Box, type Camera, type Stroke, type Point } from '../ink';
import { openBrush } from './brush';
import type { Scene, Tile } from '../scene';

declare const GPUTextureUsage: {TEXTURE_BINDING:number; COPY_DST:number; RENDER_ATTACHMENT:number};
declare const GPUBufferUsage: {VERTEX:number; COPY_DST:number; UNIFORM:number};
const tileTextureLimit=cacheBudget.gpu;
export async function renderPaper(output:Raster,onLost:()=>void,detailed:boolean,completed:(timing:GPUStats)=>void) {
  // Preserve the displayed pixels between frames. WebGPU swap-chain textures expire after presentation.
  const display=rasterContext(output);
  const work=raster();
  const surface=work.getContext('webgpu');
  if(!surface || !('configure' in surface))throw Error('WebGPU presentation unavailable');
  const context:GPUCanvasContext=surface;
  const {device,release,swiftShader:software}=await acquireDevice(onLost);
  const format=navigator.gpu.getPreferredCanvasFormat();
  type TileTexture={texture:GPUTexture;group:GPUBindGroup;revision:number};
  const tiles=new Map<Tile,TileTexture>();
  const available:TileTexture[]=[];
  let prepared:Box|undefined, baseView:GPUTextureView|undefined;
  let monitor:ReturnType<typeof gpuWork>|undefined;
  let allocated=0,resident=0,uploads=0,hits=0,misses=0;
  const releaseTexture=(texture?:GPUTexture)=>{
    if(!texture)return;
    if(detailed)resident-=texture.width*texture.height*(texture.format==='r8unorm'?1:4);
    texture.destroy();
  };
  const dropTile=(tile:Tile,reuse=false)=>{
    const cached=tiles.get(tile)!;
    tiles.delete(tile);
    if(reuse && available.length<4)available.push(cached);
    else releaseTexture(cached.texture);
  };
  let base:GPUTexture|undefined, mask:GPUTexture|undefined, tip:GPUTexture|undefined, group:GPUBindGroup|undefined;
  let vertices:GPUBuffer|undefined, params:GPUBuffer|undefined;
  let brush:ReturnType<typeof openBrush>|undefined,grain:GPUTexture|undefined;
  const close=()=>{
    monitor?.close();
    for(const tile of tiles.keys())dropTile(tile);
    for(const cached of available)releaseTexture(cached.texture);
    available.length=0;
    brush?.close();releaseTexture(tip);releaseTexture(grain);releaseTexture(base);releaseTexture(mask);
    vertices?.destroy();params?.destroy();
    context.unconfigure();release();
  };
  try {
    const queue=monitor=gpuWork(device,detailed,completed);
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
    const texture=(w:number,h:number,format:GPUTextureFormat='rgba8unorm',usage=GPUTextureUsage.COPY_DST|GPUTextureUsage.TEXTURE_BINDING)=>{
      if(detailed){
        const bytes=w*h*(format==='r8unorm'?1:4);
        allocated+=bytes;resident+=bytes;
      }
      return device.createTexture({size:[w,h],format,usage});
    };
    const attachment=GPUTextureUsage.RENDER_ATTACHMENT|GPUTextureUsage.TEXTURE_BINDING;
    const tileSampler=device.createSampler({magFilter:'linear',minFilter:'linear'});
    const tileGroup=(t:GPUTexture)=>device.createBindGroup({layout:tilePipeline.getBindGroupLayout(0),
      entries:[{binding:0,resource:tileSampler},{binding:1,resource:t.createView()}]});
    params=device.createBuffer({size:96,usage:GPUBufferUsage.UNIFORM|GPUBufferUsage.COPY_DST});
    brush=openBrush(device,brushPipeline,params);
    grain=texture(32,32);
    const repeat=device.createSampler({addressModeU:'repeat',addressModeV:'repeat',magFilter:'linear',minFilter:'linear'});
    let graphiteColor='';
    // Keep tile pixels premultiplied through upload and hardware bilinear filtering.
    function upload(target:GPUTexture,source:Raster,damage?:Box){
      const x=damage?.x??0,y=damage?.y??0;
      const width=(damage?.right??source.width)-x,height=(damage?.bottom??source.height)-y;
      if(width<=0 || height<=0)return;
      if(detailed)uploads+=width*height*4;
      device.queue.copyExternalImageToTexture({source,origin:{x,y}},
        {texture:target,origin:{x,y},premultipliedAlpha:true},[width,height]);
    }
    function draw(scene:Scene,camera:Camera,dpr:number,w:number,h:number,dirty:Box|undefined,damage:Box,
      stroke:Stroke|undefined,predicted:Point[],reset:boolean) {
      if(output.width!==w || output.height!==h){
        output.width=w;output.height=h;damage={x:0,y:0,right:w,bottom:h};reset=true;
      }
      for(const tile of tiles.keys())if(tile.canvas.width===1)dropTile(tile,true);
      const x=Math.max(0,damage.x),y=Math.max(0,damage.y);
      const width=Math.min(w,damage.right)-x,height=Math.min(h,damage.bottom)-y;
      if(width<=0 || height<=0)return;
      if(!stroke){
        prepared=undefined;
        // Avoid full texture uploads for small edits or software adapters.
        if(width*height<512*512 || !scene.entries.size || software){
          scene.paint(display,camera,dpr,damage,'low');return;
        }
      }
      uploads=hits=misses=0;
      const frame=queue.frame();
      function compositeTiles(target:GPUTextureView,bw:number,bh:number,region:Box){
        const groups:GPUBindGroup[]=[],rects:number[]=[],used=new Set<Tile>();
        scene.eachTile(camera,dpr,region,(tile,x,y,width,height)=>{
          if(!tile)return;
          let cached=tiles.get(tile);
          if(cached)tiles.delete(tile);
          else{
            cached=available.pop();
            if(!cached && tiles.size>=tileTextureLimit){
              // Queue writes follow earlier submissions. A tile referenced by this encoder
              // still needs its original storage until this frame has been submitted.
              for(const [old,storage] of tiles){
                if(used.has(old))continue;
                tiles.delete(old);cached=storage;break;
              }
            }
            if(!cached){
              const tex=texture(tile.canvas.width,tile.canvas.height,'rgba8unorm',attachment|GPUTextureUsage.COPY_DST);
              cached={texture:tex,revision:-1,group:tileGroup(tex)};
            }
            cached.revision=-1;
          }
          used.add(tile);tiles.set(tile,cached);
          if(cached.revision!==tile.revision){
            if(detailed)misses++;
            const a=cached.revision>=0 && cached.revision+1===tile.revision ? tile.damage : undefined;
            upload(cached.texture,tile.canvas,a);
            cached.revision=tile.revision;
          }else if(detailed)hits++;

          rects.push((x-region.x)*2/bw-1,1-(y-region.y)*2/bh,width*2/bw,-height*2/bh);groups.push(cached.group);
        },1);
        const pass=frame.pass({colorAttachments:[{view:target,loadOp:'clear',storeOp:'store',clearValue:[0,0,0,0]}]},!stroke);
        if(groups.length){
          const bytes=rects.length*4;
          if(!vertices || vertices.size<bytes){vertices?.destroy();vertices=device.createBuffer({size:2**Math.ceil(Math.log2(Math.max(256,bytes))),usage:GPUBufferUsage.VERTEX|GPUBufferUsage.COPY_DST});}
          device.queue.writeBuffer(vertices,0,new Float32Array(rects));
          pass.setScissorRect(0,0,region.right-region.x,region.bottom-region.y);
          pass.setPipeline(tilePipeline);pass.setVertexBuffer(0,vertices);
          groups.forEach((g,i)=>{pass.setBindGroup(0,g);pass.draw(4,1,0,i);});
        }
        pass.end();
      }
      function submit(){
        const stats=detailed?{pending:queue.pending+1,uploads,allocated,resident,hits,misses}:undefined;
        frame.submit(stats);
        while(tiles.size+available.length>tileTextureLimit)dropTile(tiles.keys().next().value!);
        if(stats)stats.resident=resident;
        display.clearRect(x,y,width,height);
        display.drawImage(work,0,0,width,height,x,y,width,height);
      }
      if(!stroke){
        if(work.width!==width)work.width=width;
        if(work.height!==height)work.height=height;
        compositeTiles(context.getCurrentTexture().createView(),width,height,{x,y,right:x+width,bottom:y+height});
        submit();return;
      }
      if(dirty || reset)prepared=undefined;
      if(!mask || mask.width!==w || mask.height!==h){
        releaseTexture(mask);releaseTexture(tip);
        mask=texture(w,h,'r8unorm',attachment);tip=texture(w,h,'r8unorm',attachment);
        group=undefined;reset=true;
      }
      // Keep the backdrop local to the damaged region. Mask history retains native pixels
      // across the full stroke, while the backdrop can discard its previous contents.
      if(!prepared || x<prepared.x || y<prepared.y || x+width>prepared.right || y+height>prepared.bottom){
        const block=128;
        const region=prepared={x:Math.floor(x/block)*block,y:Math.floor(y/block)*block,
          right:Math.min(w,Math.ceil((x+width)/block)*block),bottom:Math.min(h,Math.ceil((y+height)/block)*block)};
        const rw=region.right-region.x,rh=region.bottom-region.y;
        if(!base || base.width<rw || base.height<rh || base.width*base.height>rw*rh*4){
          releaseTexture(base);
          base=texture(rw,rh,format,attachment);baseView=base.createView();group=undefined;
        }
        compositeTiles(baseView!,base!.width,base!.height,region);
      }
      group??=device.createBindGroup({layout:inkPipeline.getBindGroupLayout(0),entries:[
        {binding:2,resource:baseView!},{binding:3,resource:mask!.createView()},{binding:4,resource:{buffer:params!}},
        {binding:5,resource:tip!.createView()},{binding:6,resource:grain!.createView()},{binding:7,resource:repeat}]});
      // Rounded allocations let adjacent pen samples reuse the same small presentation surface.
      const patchWidth=Math.min(w,Math.ceil(width/64)*64),patchHeight=Math.min(h,Math.ceil(height/64)*64);
      if(work.width!==patchWidth)work.width=patchWidth;
      if(work.height!==patchHeight)work.height=patchHeight;
      const target=context.getCurrentTexture();
      const tool={pencil:1,marker:2,eraser:3}[stroke.tool];
      const hex=stroke.color ?? (tool===2?'#f1d53c':'#282828');
      const color=parseInt(hex.slice(1),16),k=camera.zoom*dpr;
      if(tool===1 && graphiteColor!==hex){
        device.queue.writeTexture({texture:grain!},graphitePixels(hex),{bytesPerRow:128},[32,32]);graphiteColor=hex;if(detailed)uploads+=32*32*4;
      }
      const values=new Float32Array([w,h,k,tool,((color>>16)&255)/255,((color>>8)&255)/255,(color&255)/255,0,
        camera.x%32,camera.y%32,x,y,0,0,0,0,0,0,0,0,prepared.x,prepared.y,0,0]);
      if(stroke.shape){
        const s=stroke.shape,n=nib(stroke.points[Math.floor(stroke.points.length/2)],stroke);
        values.set([(s.x-camera.x)*k,(s.y-camera.y)*k,s.rx*k,s.ry*k,Math.cos(s.angle),Math.sin(s.angle),
          Math.sqrt(n.a*n.b)*k,s.kind==='line'?1:s.kind==='circle'?2:3],12);
      }
      device.queue.writeBuffer(params!,0,values);
      brush!.draw(frame,mask!,tip!,stroke,predicted,camera,dpr,reset);
      const pass=frame.pass({colorAttachments:[{view:target.createView(),loadOp:'clear',storeOp:'store',clearValue:[0,0,0,0]}]},true);
      pass.setScissorRect(0,0,width,height);
      pass.setPipeline(inkPipeline);pass.setBindGroup(0,group!);pass.draw(3);pass.end();
      submit();
    }
    return {draw,close,get pending(){return queue.pending;}};
  }catch(error){close();throw error;}
}
