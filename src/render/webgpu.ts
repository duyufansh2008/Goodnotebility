import { gpuWork, type GPUStats } from './gpu-work';
import { detailedRendering } from './pacing';
import { acquireDevice } from './device';
import glassFragment from './generated/glass.wgsl?raw';
import glassLayout from './generated/layout.json';
import type { GlassFrame, GlassImages } from './frame';

const triangle = `
struct Vertex { @builtin(position) pos: vec4f, @location(0) uv: vec2f }
@vertex fn vertex(@builtin(vertex_index) i: u32) -> Vertex {
  let uv = vec2f(f32((i << 1u) & 2u), f32(i & 2u));
  return Vertex(vec4f(uv * vec2f(2,-2) + vec2f(-1,1), 0, 1), uv);
}`;
const mipShader = triangle + `
@group(0) @binding(0) var smp: sampler;
@group(0) @binding(1) var src: texture_2d<f32>;
@fragment fn downsample(in: Vertex) -> @location(0) vec4f {
  return textureSampleLevel(src, smp, in.uv, 0);
}`;
// TypeScript's DOM library specifies the flag types but omits the WebGPU flag namespaces.
declare const GPUTextureUsage: { TEXTURE_BINDING: number; COPY_DST: number; RENDER_ATTACHMENT: number };
declare const GPUBufferUsage: { UNIFORM: number; COPY_DST: number };
type Surface = HTMLCanvasElement | OffscreenCanvas;
type Bindings = { inputs: GPUTexture[]; group: GPUBindGroup };
type View = { canvas: Surface; surface: GPUCanvasContext; textures: GlassImages<GPUTexture>; frost?: GPUTexture; finalGroup?: Bindings; frostGroup?: Bindings };
const format: GPUTextureFormat = 'rgba8unorm';

export async function openWebGPU(makeCanvas: () => Surface, onLost: () => void,
  fragment = glassFragment, layout: {uniforms: Record<string, number>; bindings: string[]} = glassLayout, detailed=detailedRendering) {
  const {device, release} = await acquireDevice(onLost);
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
  let blank:GPUTexture|undefined;
  let closed = false;
  const close = () => {
    if (closed) return;
    closed = true;
    work.close();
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
    const [glass, mip] = await Promise.all([
      glassPipeline(displayFormat),
      device.createRenderPipelineAsync({ layout: 'auto', vertex, fragment: {
        module: module(mipShader), entryPoint: 'downsample', targets,
      }}),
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
    shared.push(finalParams, frostParams);
    type WorkFrame=ReturnType<typeof work.frame>;
    const passFor = (workFrame: WorkFrame, target: GPUTextureView,last=false) => workFrame.pass({
      colorAttachments: [{ view: target, loadOp: 'clear', clearValue: [0, 0, 0, 0], storeOp: 'store' }],
    },last);
    const mipLayout = mip.getBindGroupLayout(0), glassLayout = glass.getBindGroupLayout(0);
    const textureViews = new WeakMap<GPUTexture, GPUTextureView>();
    const mipChains = new WeakMap<GPUTexture, { target: GPUTextureView; source: GPUBindGroup }[]>();
    const viewOf = (texture: GPUTexture) => {
      let view = textureViews.get(texture);
      if (!view) textureViews.set(texture, view = texture.createView());
      return view;
    };
    const mipChain = (texture: GPUTexture) => {
      let chain = mipChains.get(texture);
      if (chain) return chain;
      chain = [];
      if (texture.mipLevelCount > 1) {
        let source = texture.createView({ baseMipLevel: 0, mipLevelCount: 1 });
        for (let level = 1; level < texture.mipLevelCount; level++) {
          const target = texture.createView({ baseMipLevel: level, mipLevelCount: 1 });
          chain.push({ target, source: device.createBindGroup({ layout: mipLayout, entries: [
            { binding: 0, resource: sampler }, { binding: 1, resource: source },
          ] }) });
          source = target;
        }
      }
      mipChains.set(texture, chain);
      return chain;
    };
    const upload = (view: View, name: keyof View['textures'], image: HTMLCanvasElement | ImageBitmap, workFrame: WorkFrame) => {
      const { width, height } = image;
      let tex = view.textures[name];
      if (!tex || tex.width !== width || tex.height !== height) {
        releaseTexture(tex);
        tex = view.textures[name] = texture(width, height, name === 'front' ? 1 : 1 + Math.floor(Math.log2(Math.max(width, height))));
      }
      if(detailed)uploads+=width*height*4;
      device.queue.copyExternalImageToTexture({ source: image, flipY: true }, { texture: tex, premultipliedAlpha: true }, [width, height]);
      for (const { target, source } of mipChain(tex)) {
        const pass = passFor(workFrame, target);
        pass.setPipeline(mip);
        pass.setBindGroup(0, source);
        pass.draw(3);
        pass.end();
      }
    };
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
      for (const name of ['back', 'around', 'front'] as const) {
        const image = images[name];
        if (image) upload(v, name, image, workFrame);
      }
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
          const group = device.createBindGroup({ layout: glassLayout, entries: [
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
    return { draw, remove, close,get pending(){return work.pending;} };
  } catch (error) {
    close();
    throw error;
  }
}
