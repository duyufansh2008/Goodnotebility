import { acquireDevice } from './device';
import { colorPass, openFragment, openMipmaps, texture, textureFormat } from './gpu-fragments';
import { waveUniforms } from '../components/liquid-glass/glass-wave-uniforms';
import type { DotBuffer, FrameOptions, ScreenSlot } from '../components/liquid-glass/glass-wave-renderer';
import type { Front, WaveStyle } from '../components/liquid-glass/glass-wave-model';
import wave from './generated/wave.wgsl?raw';
import mainLayout from './generated/wave-layout.json';
import blur from './generated/wave-blur.wgsl?raw';
import blurLayout from './generated/wave-blur-layout.json';
import copy from './generated/wave-copy.wgsl?raw';
import copyLayout from './generated/wave-copy-layout.json';

declare const GPUBufferUsage:{COPY_DST:number;UNIFORM:number;VERTEX:number};
const dotsShader=`
struct Vertex { @builtin(position) pos:vec4f, @location(0) point:vec2f, @location(1) @interpolate(flat) style:f32 }
@group(0) @binding(0) var<uniform> sizes:vec4f;
@vertex fn vertex(@builtin(vertex_index) index:u32,@location(0) dot:vec3f)->Vertex {
  let corner=vec2f(f32(index&1u),f32(index>>1u))-.5;
  let pos=(dot.xy+corner*sizes.w/sizes.z)/sizes.xy;
  return Vertex(vec4f(pos*vec2f(2,-2)+vec2f(-1,1),0,1),corner*sizes.w,dot.z);
}
@fragment fn pixel(v:Vertex)->@location(0) vec4f {
  let edge=floor(v.style)*.05*sizes.z;
  return vec4f(fract(v.style)*clamp(edge-length(v.point)+.5,0,1));
}`;
type Picture={texture:GPUTexture;view:GPUTextureView};
type Screen={sharp:Picture;near?:Picture;far?:Picture};
const NEAR=7;

export async function openWave(canvas:HTMLCanvasElement,lost:()=>void){
  const {device,release}=await acquireDevice(()=>{
    dispose();lost();
  });
  let freed=false,dispose=()=>{freed=true;release();};
  try{
    const ctx=canvas.getContext('webgpu');
    if(!ctx || !('configure' in ctx))throw Error('WebGPU wave presentation unavailable');
    const format=navigator.gpu.getPreferredCanvasFormat();
    const dotModule=device.createShaderModule({code:dotsShader});
    const alpha={srcFactor:'one' as const,dstFactor:'one-minus-src-alpha' as const};
    const [mainPass,copyPass,blurPass,mipmaps,dotPass]=await Promise.all([
      openFragment(device,format,wave,mainLayout),
      openFragment(device,textureFormat,copy,copyLayout),
      openFragment(device,textureFormat,blur,blurLayout),
      openMipmaps(device),
      device.createRenderPipelineAsync({layout:'auto',primitive:{topology:'triangle-strip'},vertex:{
        module:dotModule,entryPoint:'vertex',buffers:[{arrayStride:12,stepMode:'instance',
          attributes:[{shaderLocation:0,offset:0,format:'float32x3'}]}]
      },fragment:{module:dotModule,entryPoint:'pixel',targets:[{format,blend:{color:alpha,alpha}}]}})
    ]);
    if(freed)throw Error('WebGPU wave device lost');
    ctx.configure({device,format,alphaMode:'premultiplied'});
    const main=mainPass();
    const passes=Array.from({length:4},()=>({copy:copyPass(),x:blurPass(),y:blurPass()}));
    const screens:Partial<Record<ScreenSlot,Screen>>={};
    const view=(tex:GPUTexture)=>({texture:tex,view:tex.createView()});
    const blank=view(texture(device,1,1)),surfaces=new Map<string,Picture>();
    const uniforms=waveUniforms();
    const dotParams=device.createBuffer({size:16,usage:GPUBufferUsage.UNIFORM|GPUBufferUsage.COPY_DST});
    const dotBind=device.createBindGroup({layout:dotPass.getBindGroupLayout(0),entries:[{binding:0,resource:{buffer:dotParams}}]});
    let dotBuffer:GPUBuffer|undefined;
    let width=1,height=1,far=-1,farDirty=false;
    const freshScreens=new Set<ScreenSlot>();
    const retired:GPUTexture[]=[];
    const drop=(screen:Screen|undefined)=>{
      screen?.sharp.texture.destroy();screen?.near?.texture.destroy();screen?.far?.texture.destroy();
    };
    const close=dispose=()=>{
      if(freed)return;
      freed=true;
      ctx.unconfigure();main.destroy();blank.texture.destroy();dotBuffer?.destroy();dotParams.destroy();
      for(const p of passes){p.copy.destroy();p.x.destroy();p.y.destroy();}
      for(const p of surfaces.values())p.texture.destroy();
      for(const screen of Object.values(screens))drop(screen);
      for(const tex of retired)tex.destroy();
      release();
    };
    const setSize=(w:number,h:number)=>{width=Math.max(w,1);height=Math.max(h,1);};
    const clear=()=>{
      if(freed)return;
      const encoder=device.createCommandEncoder();
      prepareScreens(encoder);
      colorPass(encoder,ctx.getCurrentTexture().createView()).end();
      submit(encoder);
    };
    const blurScreen=(encoder:GPUCommandEncoder,screen:Screen,slot:number,includeNear:boolean)=>{
      for(const k of ['near','far'] as const){
        if(k==='near' && !includeNear)continue;
        const {sharp}=screen;
        const sigma=(k==='near'?NEAR:Math.max(far,NEAR))*sharp.texture.width/width;
        const factor=Math.max(1,Math.round(sigma/5));
        const w=Math.max(1,Math.round(sharp.texture.width/factor)),h=Math.max(1,Math.round(sharp.texture.height/factor));
        let small=screen[k];
        if(!small || small.texture.width!==w || small.texture.height!==h){
          small?.texture.destroy();screen[k]=small=view(texture(device,w,h));
        }
        const key=w+'x'+h;
        let scratch=surfaces.get(key);
        if(!scratch){
          // The effects only need a handful of working sizes during an active turn.
          if(surfaces.size>=6){
            const old=surfaces.keys().next().value!;
            // Any earlier encoded pass can still refer to this target. Drop after queue submission.
            retired.push(surfaces.get(old)!.texture);surfaces.delete(old);
          }
          scratch=view(texture(device,w,h));surfaces.set(key,scratch);
        }
        const p=passes[slot*2+(k==='near'?0:1)];
        const draw=(target:Picture,input:Picture,program:typeof p.copy)=>{
          const pass=colorPass(encoder,target.view);
          program.draw(pass,[input.view]);pass.end();
        };
        p.copy.set('uLod',Math.log2(factor));draw(small,sharp,p.copy);
        p.x.set('uSigma',Math.max(sigma/factor,.01));p.x.set('uStep',1/w,0);draw(scratch,small,p.x);
        p.y.set('uSigma',Math.max(sigma/factor,.01));p.y.set('uStep',0,1/h);draw(small,scratch,p.y);
      }
    };
    const submit=(encoder:GPUCommandEncoder)=>{
      device.queue.submit([encoder.finish()]);
      for(const tex of retired)tex.destroy();
      retired.length=0;
    };
    function prepareScreens(encoder:GPUCommandEncoder){
      for(const which of ['content','revealed'] as const){
        const screen=screens[which],fresh=freshScreens.has(which);
        if(!screen || (!fresh && !farDirty))continue;
        if(fresh)mipmaps(target=>colorPass(encoder,target),screen.sharp.texture);
        blurScreen(encoder,screen,which==='content'?0:1,fresh);
      }
      freshScreens.clear();
      farDirty=false;
    }
    canvas.dataset.renderer='webgpu';
    return {
      ok:true,maxTextureSize:device.limits.maxTextureDimension2D,get lost(){return freed;},
      dispose:close,setSize,clear,
      setScreen(source:HTMLCanvasElement,w:number,h:number,sigma:number,which:ScreenSlot='content'){
        if(freed)return;
        setSize(w,h);
        if(far!==sigma){far=sigma;farDirty=true;}
        let screen=screens[which];
        if(!screen || screen.sharp.texture.width!==source.width || screen.sharp.texture.height!==source.height){
          drop(screen);screens[which]=screen={sharp:view(texture(device,source.width,source.height,true))};
        }
        const {sharp}=screen;
        device.queue.copyExternalImageToTexture({source},{texture:sharp.texture},[source.width,source.height]);
        freshScreens.add(which);
      },
      setBlur(sigma:number){
        if(freed || far===sigma)return;
        far=sigma;farDirty=true;
      },
      render(front:Front|null,style:WaveStyle,lumps:Float32Array,dots:DotBuffer|null,options:FrameOptions={}){
        if(freed)return;
        if(!front){clear();return;}
        const content=screens.content,revealed=(options.same?content:screens.revealed)??content;
        const w=canvas.width,h=canvas.height;
        main.set('uSize',width,height);main.set('uPx',w,h);
        uniforms(main.set,main.array,front,style,lumps,options,true,!!content,revealed===content);
        const inputs=(s?:Screen)=>[s?.sharp.view??blank.view,s?.near?.view??blank.view,s?.far?.view??blank.view];
        const encoder=device.createCommandEncoder();
        prepareScreens(encoder);
        const pass=colorPass(encoder,ctx.getCurrentTexture().createView());
        main.draw(pass,[...inputs(content),...inputs(revealed)]);
        if(dots?.count){
          if(!dotBuffer || dotBuffer.size<dots.data.byteLength){
            dotBuffer?.destroy();
            dotBuffer=device.createBuffer({size:dots.data.byteLength,usage:GPUBufferUsage.VERTEX|GPUBufferUsage.COPY_DST});
          }
          const scale=w/width;
          device.queue.writeBuffer(dotBuffer,0,dots.data as Float32Array<ArrayBuffer>,0,dots.count*3);
          device.queue.writeBuffer(dotParams,0,new Float32Array([width,height,scale,Math.ceil((style.particleSize+1)*scale)+2]));
          pass.setPipeline(dotPass);pass.setBindGroup(0,dotBind);pass.setVertexBuffer(0,dotBuffer);
          pass.draw(4,dots.count);
        }
        pass.end();submit(encoder);
      }
    };
  }catch(error){dispose();throw error;}
}
