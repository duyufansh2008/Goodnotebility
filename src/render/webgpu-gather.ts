import { acquireDevice } from './device';
import { colorPass,openFragment,openMipmaps,texture } from './gpu-fragments';
import type { Rect } from './frame';
import shader from './generated/gather.wgsl?raw';
import layout from './generated/gather-layout.json';

export async function openGather(canvas:HTMLCanvasElement,onLost:()=>void){
  const {device,release}=await acquireDevice(()=>{close();onLost();});
  let closed=false,close=()=>{closed=true;release();};
  try{
    const ctx=canvas.getContext('webgpu');
    if(!ctx || !('configure' in ctx))throw Error('Gather canvas unavailable');
    const format=navigator.gpu.getPreferredCanvasFormat();
    const [pass,mips]=await Promise.all([openFragment(device,format,shader,layout),openMipmaps(device)]);
    if(closed)throw Error('Gather device lost');
    ctx.configure({device,format,alphaMode:'premultiplied'});
    let image:GPUTexture|undefined,view:GPUTextureView|undefined,dirty=false;
    const program=pass();
    close=()=>{
      if(closed)return;
      closed=true;
      image?.destroy();program.destroy();ctx.unconfigure();release();
    };
    const draw=(clip?:Rect)=>{
      if(closed)return;
      const encoder=device.createCommandEncoder();
      if(clip && dirty && image){mips(target=>colorPass(encoder,target),image);dirty=false;}
      const render=colorPass(encoder,ctx.getCurrentTexture().createView());
      if(clip && view && clip.w>0 && clip.h>0){
        render.setScissorRect(clip.x,clip.y,clip.w,clip.h);
        program.set('uTarget',canvas.width,canvas.height);
        program.draw(render,[view]);
      }
      render.end();device.queue.submit([encoder.finish()]);
    };
    canvas.dataset.renderer='webgpu';
    return {
      set:program.set,clear:()=>draw(),draw,close,
      upload(source:HTMLCanvasElement){
        if(closed)return;
        if(image?.width!==source.width || image.height!==source.height){
          image?.destroy();image=texture(device,source.width,source.height,true);view=image.createView();
        }
        device.queue.copyExternalImageToTexture({source},{texture:image,premultipliedAlpha:true},[source.width,source.height]);
        dirty=true;
      }
    };
  }catch(error){close();throw error;}
}
