import {initializeWorkerLanguage} from '../locales/i18n';
import { Scene } from '../canvas/scene';
import type { Stroke } from '../ink/ink';
import { renderPaper } from './paper';
import type { PaperReply, PaperRequest } from './paper-frame';
import { canvasMath, prepareMath } from '../text/canvas-math';

const scene=new Scene();
let output:OffscreenCanvas;
let renderer:Awaited<ReturnType<typeof renderPaper>>,active:Stroke|undefined;
const reply=(value:PaperReply)=>self.postMessage(value,{transfer:typeof value==='object' && value.type==='drawn' && value.patch?[value.patch]:[]});
self.onmessage=async({data}:MessageEvent<PaperRequest>)=>{
  try{
    if('output' in data){
      initializeWorkerLanguage(data.language);output=data.output;
      renderer=await renderPaper(data.output,()=>reply('failed'),data.detailed,timing=>reply({type:'capacity',timing}));reply('ready');return;
    }
    if('tile' in data){
      const {tile:address,revision}=data;
      let image:ImageBitmap|undefined;
      try{
        const tile=scene.tile(address.x,address.y,address.scale);
        if(tile)image=await createImageBitmap(tile.canvas);
      }catch{/* An optional warmup must not interrupt a stroke. */}
      self.postMessage({type:'tile',address,revision,image} satisfies PaperReply,{transfer:image?[image]:[]});
      return;
    }
    const start=performance.now();
    const f=data.frame;
    if(!canvasMath)for(const [,item] of f.edits){
      if(item?.tool!=='text')continue;
      const math=prepareMath([item]);
      if(math){await math;break;}
    }
    for(const [id,item] of f.edits){
      const old=scene.get(id);
      if(old)scene.set(old,false);
      if(item)scene.set(item,true);
    }
    if(!f.stroke || !f.offset)active=f.stroke;
    else{
      if(!active || active.id!==f.stroke.id || active.points.length!==f.offset)throw Error('Ink samples out of order');
      for(const point of f.stroke.points)active.points.push(point);
      active.shape=f.stroke.shape;
    }
    renderer.draw(scene,f.camera,f.dpr,f.w,f.h,f.dirty,f.damage,active,f.predicted,f.reset);
    // Only a completed image may replace the navigation layer. Keep a private
    // retained surface and transfer the modified rectangle, never read pixels.
    const {damage,version,w,h}=f;
    const x=Math.max(0,damage.x),y=Math.max(0,damage.y);
    const width=Math.min(w,damage.right)-x,height=Math.min(h,damage.bottom)-y;
    const patch=width===w && height===h && output.transferToImageBitmap ? output.transferToImageBitmap() :
      width>0 && height>0 ? await createImageBitmap(output,x,y,width,height) : undefined;
    reply({type:'drawn',version,patch,x,y,pending:renderer.pending,cpuMs:performance.now()-start});
  }catch{reply('failed');}
};
