// Standard fullscreen passes used by the page transitions.
declare const GPUTextureUsage:{TEXTURE_BINDING:number;COPY_DST:number;RENDER_ATTACHMENT:number};
declare const GPUShaderStage:{FRAGMENT:number};
declare const GPUBufferUsage:{UNIFORM:number;COPY_DST:number};
type Layout={uniforms:Record<string,number>;bindings:string[]};
export const textureFormat:GPUTextureFormat='rgba8unorm';
export const fullscreen=`
struct V { @builtin(position) pos:vec4f, @location(0) uv:vec2f }
@vertex fn main(@builtin(vertex_index) i:u32)->V {
  let uv=vec2f(f32((i << 1u)&2u),f32(i&2u));
  return V(vec4f(uv*vec2f(2,-2)+vec2f(-1,1),0,1),uv);
}`;
export function texture(device:GPUDevice,w:number,h:number,mip=false){
  return device.createTexture({size:[w,h],format:textureFormat,
    mipLevelCount:mip?1+Math.floor(Math.log2(Math.max(w,h))):1,
    usage:GPUTextureUsage.TEXTURE_BINDING|GPUTextureUsage.COPY_DST|GPUTextureUsage.RENDER_ATTACHMENT});
}
export function colorPass(encoder:GPUCommandEncoder,view:GPUTextureView){
  return encoder.beginRenderPass({colorAttachments:[{view,loadOp:'clear',storeOp:'store',clearValue:[0,0,0,0]}]});
}
export async function openFragment(device:GPUDevice,format:GPUTextureFormat,source:string,layout:Layout){
  const sampler=device.createSampler({magFilter:'linear',minFilter:'linear',mipmapFilter:'linear'});
  const bindings=device.createBindGroupLayout({entries:[
    {binding:0,visibility:GPUShaderStage.FRAGMENT,buffer:{type:'uniform'}},{binding:1,visibility:GPUShaderStage.FRAGMENT,sampler:{type:'filtering'}},
    ...layout.bindings.map((_,i)=>({binding:2+i,visibility:GPUShaderStage.FRAGMENT,texture:{sampleType:'float' as const}})),
  ]});
  const pipeline=await device.createRenderPipelineAsync({
    layout:device.createPipelineLayout({bindGroupLayouts:[bindings]}),
    vertex:{module:device.createShaderModule({code:fullscreen}),entryPoint:'main'},
    fragment:{module:device.createShaderModule({code:'diagnostic(off, derivative_uniformity);\n'+source}),
      entryPoint:'main',targets:[{format}]}
  });
  const size=Object.keys(layout.uniforms).length*4;
  function instance(){
    const buffer=device.createBuffer({size:size*4,usage:GPUBufferUsage.UNIFORM|GPUBufferUsage.COPY_DST});
    const values=new Float32Array(size);
    let inputs:GPUTextureView[]|undefined,group:GPUBindGroup;
    return {
      set(name:string,...components:number[]){values.set(components,layout.uniforms[name]*4);},
      array(name:string,components:Float32Array,width:number){
        const base=(layout.uniforms[name+'[0]']??layout.uniforms[name])*4;
        for(let i=0;i<components.length;i++)values[base+Math.floor(i/width)*4+i%width]=components[i];
      },
      draw(pass:GPURenderPassEncoder,views:GPUTextureView[]){
        if(!inputs || views.some((view,i)=>inputs![i]!==view)){
          inputs=views;
          group=device.createBindGroup({layout:bindings,entries:[
            {binding:0,resource:{buffer}},{binding:1,resource:sampler},...views.map((view,i)=>({binding:2+i,resource:view})),
          ]});
        }
        device.queue.writeBuffer(buffer,0,values);
        pass.setPipeline(pipeline);pass.setBindGroup(0,group);pass.draw(3);
      },
      destroy:()=>buffer.destroy()
    };
  }
  return instance;
}

const mipmapsByDevice=new WeakMap<GPUDevice,ReturnType<typeof createMipmaps>>();
export function openMipmaps(device:GPUDevice){
  let mipmaps=mipmapsByDevice.get(device);
  if(!mipmaps){mipmaps=createMipmaps(device);mipmapsByDevice.set(device,mipmaps);}
  return mipmaps;
}

async function createMipmaps(device:GPUDevice){
  const pipeline=await device.createRenderPipelineAsync({
    layout:'auto',vertex:{module:device.createShaderModule({code:fullscreen}),entryPoint:'main'},
    fragment:{module:device.createShaderModule({code:`
      @group(0) @binding(0) var linear:sampler;
      @group(0) @binding(1) var source:texture_2d<f32>;
      @fragment fn main(@location(0) uv:vec2f)->@location(0) vec4f{return textureSampleLevel(source,linear,uv,0);}
    `}),entryPoint:'main',targets:[{format:textureFormat}]}
  });
  const sampler=device.createSampler({magFilter:'linear',minFilter:'linear'});
  const chains=new WeakMap<GPUTexture,{target:GPUTextureView;group:GPUBindGroup}[]>();
  return (begin:(view:GPUTextureView)=>GPURenderPassEncoder,tex:GPUTexture)=>{
    let chain=chains.get(tex);
    if(!chain){
      chain=[];
      let source=tex.createView({baseMipLevel:0,mipLevelCount:1});
      for(let i=1;i<tex.mipLevelCount;i++){
        const target=tex.createView({baseMipLevel:i,mipLevelCount:1});
        const group=device.createBindGroup({layout:pipeline.getBindGroupLayout(0),entries:[
          {binding:0,resource:sampler},{binding:1,resource:source}
        ]});
        chain.push({target,group});source=target;
      }
      chains.set(tex,chain);
    }
    for(const {target,group} of chain){
      const pass=begin(target);
      pass.setPipeline(pipeline);pass.setBindGroup(0,group);pass.draw(3);pass.end();
    }
  };
}
