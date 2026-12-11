import { gpuWork, type GPUStats } from './gpu-work';
import { detailedRendering } from './pacing';
import { acquireDevice } from './device';
import { openMipmaps } from './gpu-fragments';
import glassFragment from './generated/glass.wgsl?raw';
import paperFragment from './generated/paper-lens.wgsl?raw';
import glassLayout from './generated/layout.json';
import type { GlassFrame, GlassImages, Rect } from './frame';

const triangle = `
struct Vertex { @builtin(position) pos: vec4f, @location(0) uv: vec2f }
@vertex fn vertex(@builtin(vertex_index) i: u32) -> Vertex {
  let uv = vec2f(f32((i << 1u) & 2u), f32(i & 2u));
  return Vertex(vec4f(uv * vec2f(2,-2) + vec2f(-1,1), 0, 1), uv);
}`;
// TypeScript's DOM library specifies the flag types but omits the WebGPU flag namespaces.
declare const GPUTextureUsage: { TEXTURE_BINDING: number; COPY_DST: number; RENDER_ATTACHMENT: number };
declare const GPUBufferUsage: { UNIFORM: number; COPY_DST: number };
type Surface = HTMLCanvasElement | OffscreenCanvas;
type Bindings = { inputs: GPUTexture[]; group: GPUBindGroup };
type TextureSlots=GlassImages<GPUTexture> & {was?:GPUTexture;next?:GPUTexture};
type AtlasLens={rect:Rect;values:Float32Array};
type View = { canvas: Surface; surface: GPUCanvasContext; textures: TextureSlots; frost?: GPUTexture; finalGroup?: Bindings; frostGroup?: Bindings;mirrorGroup?:Bindings };
const mixShader = triangle + `
@group(0) @binding(0) var smp: sampler;
@group(0) @binding(1) var before: texture_2d<f32>;
@group(0) @binding(2) var next: texture_2d<f32>;
@group(0) @binding(3) var<uniform> fade: vec4f;
@fragment fn reflection(in: Vertex) -> @location(0) vec4f {
  let uv = in.pos.xy / vec2f(textureDimensions(next));
  return mix(textureSampleLevel(before,smp,uv+fade.xy,0),textureLoad(next,vec2i(in.pos.xy),0),fade.z);
}`;
const format: GPUTextureFormat = 'rgba8unorm';

export async function openWebGPU(makeCanvas: () => Surface, onLost: () => void,
  fragment = glassFragment, layout: {uniforms: Record<string, number>; bindings: string[]} = glassLayout, detailed=detailedRendering) {
  const {device, swiftShader, release} = await acquireDevice(onLost);
  const work=gpuWork(device,detailed,()=>{});
  let uploads=0,allocated=0,resident=0;
  const sizes=new WeakMap<GPUTexture,number>();
  function releaseTexture(texture?:GPUTexture){
    if(!texture)return;
    if(detailed)resident-=sizes.get(texture)??0;
    texture.destroy();
  }
  const views = new Map<number, View>();
  const shared: GPUBuffer[] = [];
  const remove = (id: number) => {
    const view = views.get(id);
    if (!view) return;
    for (const tex of Object.values(view.textures)) releaseTexture(tex);
    releaseTexture(view.frost);
    view.surface.unconfigure();
    views.delete(id);
  };
  const atlases=new Set<()=>void>();
  let blank:GPUTexture|undefined;
  let closed = false;
  const close = () => {
    if (closed) return;
    closed = true;
    work.close();
    for(const dispose of atlases)dispose();
    for (const id of views.keys()) remove(id);
    releaseTexture(blank);
    for (const resource of shared) resource.destroy();
    release();
  };
  try {
    const displayFormat = navigator.gpu.getPreferredCanvasFormat();
    const module = (code: string) => device.createShaderModule({ code });
    const vertex = { module: module(triangle), entryPoint: 'vertex' };
    const glassVertex = { module: module(`@vertex fn vertex(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
      return vec4f(vec2f(f32((i << 1u) & 2u), f32(i & 2u)) * 2.0 - 1.0, 0, 1);
    }`), entryPoint: 'vertex' };
    const targets = [{ format }];
    const optics = module('diagnostic(off, derivative_uniformity);\n' + fragment);
    const glassPipeline = (target: GPUTextureFormat) => device.createRenderPipelineAsync({ layout: 'auto', vertex: glassVertex,
      fragment: { module: optics, entryPoint: 'main', targets: [{ format: target }] } });
    const opticsEngine=fragment===glassFragment;
    const alphaBlend={srcFactor:'one' as const,dstFactor:'one-minus-src-alpha' as const};
    const [glass, buildMipmaps, atlasPipeline, reflectionPipeline] = await Promise.all([
      glassPipeline(displayFormat),
      openMipmaps(device),
      opticsEngine && !swiftShader ? device.createRenderPipelineAsync({layout:'auto',vertex:glassVertex,fragment:{
        module:module('diagnostic(off, derivative_uniformity);\n'+paperFragment),entryPoint:'main',
        targets:[{format:displayFormat,blend:{color:alphaBlend,alpha:alphaBlend}}]
      }}) : undefined,
      opticsEngine ? device.createRenderPipelineAsync({layout:'auto',vertex,fragment:{
        module:module(mixShader),entryPoint:'reflection',targets
      }}) : undefined,
    ]);
    const sampler = device.createSampler({ minFilter: 'linear', magFilter: 'linear', mipmapFilter: 'linear' });
    const texture = (width: number, height: number, mipLevelCount = 1, pixelFormat = format) => {
      const result = device.createTexture({
        size: [width, height], format: pixelFormat, mipLevelCount,
        usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST | GPUTextureUsage.RENDER_ATTACHMENT,
      });
      if(detailed){
        let bytes=0;
        for(let level=0;level<mipLevelCount;level++)bytes+=Math.max(1,width>>level)*Math.max(1,height>>level)*4;
        sizes.set(result,bytes);allocated+=bytes;resident+=bytes;
      }
      return result;
    };
    const empty = blank = texture(1, 1);
    const buffer = () => device.createBuffer({
      size: Object.keys(layout.uniforms).length * 16, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST,
    });
    const finalParams = buffer(), frostParams = buffer();
    const mixParams=opticsEngine ? device.createBuffer({size:16,usage:GPUBufferUsage.UNIFORM|GPUBufferUsage.COPY_DST}):undefined;
    shared.push(finalParams,frostParams);
    if(mixParams)shared.push(mixParams);
    type WorkFrame=ReturnType<typeof work.frame>;
    const passFor = (workFrame: WorkFrame, target: GPUTextureView,last=false) => workFrame.pass({
      colorAttachments: [{ view: target, loadOp: 'clear', clearValue: [0, 0, 0, 0], storeOp: 'store' }],
    },last);
    const glassBindings = glass.getBindGroupLayout(0);
    const textureViews = new WeakMap<GPUTexture, GPUTextureView>();
    const viewOf = (texture: GPUTexture) => {
      let view = textureViews.get(texture);
      if (!view) textureViews.set(texture, view = texture.createView());
      return view;
    };
    function mipmaps(workFrame:WorkFrame,tex:GPUTexture){
      buildMipmaps(target=>passFor(workFrame,target),tex);
    }
    function transfer(tex:GPUTexture,image:HTMLCanvasElement|ImageBitmap,part:Rect,dstX:number,dstY:number,flipY:boolean){
      if(detailed)uploads+=part.w*part.h*4;
      device.queue.copyExternalImageToTexture({source:image,origin:{x:part.x,y:part.y},flipY},
        {texture:tex,origin:{x:dstX,y:dstY},premultipliedAlpha:true},[part.w,part.h]);
    }
    function storage(previous:GPUTexture|undefined,w:number,h:number,withMipmaps=true){
      if(previous?.width===w && previous.height===h)return previous;
      releaseTexture(previous);
      return texture(w,h,withMipmaps?1+Math.floor(Math.log2(Math.max(w,h))):1);
    }
    function upload(v:View,name:keyof TextureSlots,image:HTMLCanvasElement|ImageBitmap,workFrame:WorkFrame,part?:Rect|null){
      const {width,height}=image;
      const old=v.textures[name];
      const tex=v.textures[name]=storage(old,width,height,name!=='front');
      const area=old===tex && part ? part : {x:0,y:0,w:width,h:height};
      transfer(tex,image,area,area.x,height-area.y-area.h,true);
      mipmaps(workFrame,tex);
    }
    function reflectionPass(v:View,frame:GlassFrame,images:GlassImages<HTMLCanvasElement|ImageBitmap>,workFrame:WorkFrame){
      const r=frame.reflection,t=v.textures;
      if(r?.settled)[t.around,t.next]=[t.next,t.around];
      if(images.around){
        if(r?.begun)[t.around,t.was]=[t.was,t.around];
        upload(v,r?.blend?'next':'around',images.around,workFrame);
      }
      if(!r?.blend || !t.next)return;
      const {dx,dy,share}=r.blend;
      if(share>=1){[t.around,t.next]=[t.next,t.around];return;}
      const target=t.around=storage(t.around,t.next.width,t.next.height);
      device.queue.writeBuffer(mixParams!,0,new Float32Array([dx,dy,share,0]));
      const pass=passFor(workFrame,target.createView({baseMipLevel:0,mipLevelCount:1}));
      pass.setPipeline(reflectionPipeline!);
      const prior=t.was??empty;
      if(v.mirrorGroup?.inputs[0]!==prior || v.mirrorGroup?.inputs[1]!==t.next){
        const group=device.createBindGroup({layout:reflectionPipeline!.getBindGroupLayout(0),entries:[
          {binding:0,resource:sampler},{binding:1,resource:viewOf(prior)},{binding:2,resource:viewOf(t.next)},
          {binding:3,resource:{buffer:mixParams!}}
        ]});
        v.mirrorGroup={inputs:[prior,t.next],group};
      }
      pass.setBindGroup(0,v.mirrorGroup!.group);
      pass.draw(3);pass.end();
      mipmaps(workFrame,target);
    }
    const draw = (frame: GlassFrame, images: GlassImages<HTMLCanvasElement | ImageBitmap>, complete?:(timing:GPUStats)=>void) => {
      let v = views.get(frame.id);
      if (!v) {
        // A snapshot can trail the submitted frame on mobile WebKit. Each lens owns
        // its presentation surface, so a button's pixels cannot become the menu's.
        const canvas = makeCanvas();
        canvas.width = frame.width;
        canvas.height = frame.height;
        const surface = canvas.getContext('webgpu');
        if (!surface || !('configure' in surface)) throw Error('WebGPU canvas unavailable');
        surface.configure({ device, format: displayFormat, alphaMode: 'premultiplied' });
        v = { canvas, surface, textures: {} };
        views.set(frame.id, v);
      }
      const {canvas, surface} = v;
      if (canvas.width !== frame.width) canvas.width = frame.width;
      if (canvas.height !== frame.height) canvas.height = frame.height;
      const workFrame=work.frame(!!complete || detailed);
      for (const name of ['back','front'] as const) {
        const image = images[name];
        if (image) upload(v,name,image,workFrame,name==='back'?frame.part:undefined);
      }
      reflectionPass(v,frame,images,workFrame);
      const drawPass = (target: GPUTextureView, params: GPUBuffer, frostPic: GPUTexture, clip: GlassFrame['clip'],last=false) => {
        device.queue.writeBuffer(params, 0, frame.values);
        const textures = {
          uBack: v.textures.back, uFront: frame.front && v.textures.front,
          uAround: frame.around && v.textures.around, uFrostPic: frostPic,
        };
        const pass = passFor(workFrame, target,last);
        pass.setPipeline(glass);
        const key = params === finalParams ? 'finalGroup' : 'frostGroup';
        const inputs = layout.bindings.map(name => textures[name as keyof typeof textures] || empty);
        const previous = v[key];
        if (previous && inputs.every((texture, i) => texture === previous.inputs[i])) {
          pass.setBindGroup(0, previous.group);
        } else {
          const group = device.createBindGroup({ layout: glassBindings, entries: [
            { binding: 0, resource: { buffer: params } }, { binding: 1, resource: sampler },
            ...inputs.map((texture, i) => ({ binding: 2 + i, resource: viewOf(texture) })),
          ] });
          v[key] = { inputs, group };
          pass.setBindGroup(0, group);
        }
        if (clip) pass.setScissorRect(clip.x, clip.y, clip.w, clip.h);
        pass.draw(3);
        pass.end();
      };
      if (frame.frost >= 2) {
        const w = Math.ceil(frame.width / frame.frost) + 1, h = Math.ceil(frame.height / frame.frost) + 1;
        if (v.frost?.width !== w || v.frost.height !== h) {
          releaseTexture(v.frost);
          v.frost = texture(w, h, 1, displayFormat);
        }
        const offset = layout.uniforms.uFrostPass * 4;
        frame.values.set([1, frame.frost, 1 / (frame.frost * w), 1 / (frame.frost * h)], offset);
        drawPass(viewOf(v.frost), frostParams, empty, null);
        frame.values[offset] = 2;
      }
      drawPass(surface.getCurrentTexture().createView(), finalParams, frame.frost >= 2 && v.frost || empty, frame.clip,true);
      workFrame.submit(detailed?{pending:work.pending+1,uploads,allocated,resident}:undefined,complete);

      return canvas;
    };
    function createAtlas(canvas:HTMLCanvasElement){
      const surface=canvas.getContext('webgpu');
      if(!surface || !('configure' in surface) || !atlasPipeline)throw Error('WebGPU atlas presentation unavailable');
      surface.configure({device,format:displayFormat,alphaMode:'premultiplied'});
      const slots=Object.keys(glassLayout.uniforms).length*16;
      const alignment=device.limits.minUniformBufferOffsetAlignment;
      const stride=Math.ceil(slots/alignment)*alignment;
      let texture:GPUTexture|undefined, params:GPUBuffer|undefined;
      let groups:GPUBindGroup[]=[];
      let uniforms=new Float32Array(0);
      let dirty=false;
      const dispose=()=>{
        if(!atlases.delete(dispose))return;
        surface.unconfigure();releaseTexture(texture);params?.destroy();
        texture=undefined;params=undefined;groups=[];
      };
      atlases.add(dispose);
      return {
        max:device.limits.maxTextureDimension2D,
        upload(image:HTMLCanvasElement,w:number,h:number,area:Rect,x:number,y:number){
          const old=texture;
          texture=storage(old,w,h);
          if(texture!==old)groups=[];
          transfer(texture,image,area,x,y,false);
          dirty=true;
        },
        draw(lenses:AtlasLens[]){
          if(!texture || !lenses.length)return false;
          if(!params || params.size<stride*lenses.length){
            params?.destroy();
            params=device.createBuffer({size:stride*lenses.length,usage:GPUBufferUsage.COPY_DST|GPUBufferUsage.UNIFORM});
            uniforms=new Float32Array(params.size/4);
            groups=[];
          }
          lenses.forEach(({values},index)=>uniforms.set(values,stride*index/4));
          device.queue.writeBuffer(params,0,uniforms,0,stride*lenses.length/4);
          const encoder=work.frame(detailed);
          if(dirty){mipmaps(encoder,texture);dirty=false;}
          const pass=passFor(encoder,surface.getCurrentTexture().createView(),true);
          pass.setPipeline(atlasPipeline);
          lenses.forEach(({rect},index)=>{
            const group=groups[index]??=(device.createBindGroup({layout:atlasPipeline.getBindGroupLayout(0),entries:[
              {binding:0,resource:{buffer:params!,offset:stride*index,size:slots}},
              {binding:1,resource:sampler},
              {binding:2,resource:viewOf(texture!)}
            ]}));
            pass.setScissorRect(rect.x,rect.y,rect.w,rect.h);
            pass.setBindGroup(0,group);pass.draw(3);
          });
          pass.end();
          encoder.submit(detailed?{pending:work.pending+1,uploads,allocated,resident}:undefined,detailed?timing=>{
            window.dispatchEvent(new CustomEvent('write-gpu-metrics',{detail:{layer:'glass-atlas',...timing}}));
          }:undefined);
          return true;
        },
        close:dispose
      };
    }
    return { draw, remove, close,createAtlas,swiftShader,get pending(){return work.pending;} };
  } catch (error) {
    close();
    throw error;
  }
}
