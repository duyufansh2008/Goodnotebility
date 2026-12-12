import {initializeWorkerLanguage} from '../i18n';
import { Scene } from '../scene';
import type { Stroke } from '../ink';
import { renderPaper } from './paper';
import type { PaperReply, PaperRequest } from './paper-frame';
import { canvasMath, prepareMath } from '../canvas-math';

const scene=new Scene();
let renderer:Awaited<ReturnType<typeof renderPaper>>,active:Stroke|undefined;
const reply=(value:PaperReply)=>self.postMessage(value);
self.onmessage=async({data}:MessageEvent<PaperRequest>)=>{
  try{
    if('output' in data){
      initializeWorkerLanguage(data.language);
      renderer=await renderPaper(data.output,()=>reply('failed'),data.detailed,timing=>reply({type:'capacity',timing}));reply('ready');return;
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
    reply({type:'drawn',pending:renderer.pending,cpuMs:performance.now()-start});
  }catch{reply('failed');}
};
