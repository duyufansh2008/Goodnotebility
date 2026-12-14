import {tr} from '../locales/i18n';
import {splitAnswer,storedExercise} from './intelligent-answer';
import {renderedPage,sheetPages} from '../text/sheet';
import {newId,overlap,type Box,type Camera} from '../ink/ink';
import {pageFrames,type DocumentItem} from '../documents/documents';
import type {Scene} from '../canvas/scene';
import type {Proposal} from '../../shared/assistant-artifacts';
import {fontFamily,layoutText,type TextItem} from '../text/text';

export function artifactDocument(p:Extract<Proposal,{kind:'diagram'|'sheet'}>):DocumentItem {
  const pages=p.kind==='sheet'?sheetPages(p.rows):[renderedPage(640,400,g=>{
    g.lineWidth=2;g.lineJoin='round';g.lineCap='round';
    for(const {points,color} of p.diagram.lines){
      g.strokeStyle=color;g.beginPath();g.moveTo(...points[0]);
      for(const pt of points.slice(1))g.lineTo(...pt);
      g.stroke();
    }
    g.font='15px '+fontFamily;g.fillStyle='#283844';g.textBaseline='middle';
    for(const l of p.diagram.labels){
      const w=g.measureText(l.text).width;
      g.fillText(l.text,Math.max(3,Math.min(l.x,637-w)),Math.max(10,Math.min(390,l.y)),634);
    }
  })];
  return {id:newId(),tool:'document',x:0,y:0,pages,name:p.title.replace(/[\\/:*?"<>|]/g,' ').trim()+(p.kind==='sheet'?'.xlsx':'.png'),
    kind:p.kind==='sheet'?'sheet':'image',...(p.kind==='sheet' && {rows:p.rows})};
}

export function placeOutput(scene:Scene,camera:Camera,w:number,h:number,size:number,color:string,output:string|DocumentItem,chat?:Box|null):TextItem|DocumentItem{
  const view={x:camera.x,y:camera.y,right:camera.x+w/camera.zoom,bottom:camera.y+h/camera.zoom};
  let nearest:TextItem|undefined, distance=Infinity;
  const occupied:Box[]=chat?[chat]:[];
  for(const {stroke,box} of scene.entries.values()){
    occupied.push(box);
    if(stroke.tool==='text' && overlap(view,box)){
      const d=Math.hypot(box.x-(view.x+view.right)/2,box.y-(view.y+view.bottom)/2);
      if(d<distance){distance=d;nearest=stroke;}
    }
  }
  for(const doc of scene.documents.values())occupied.push(...pageFrames(doc).map(f=>f.box));
  const x=view.x+24/camera.zoom,y=view.y+60/camera.zoom,gap=24/camera.zoom;
  const id=newId();
  const parts=typeof output==='string'?splitAnswer(output):undefined;
  const code=parts && parts.text.length<=16000?storedExercise(parts.program):undefined;
  const item:TextItem|DocumentItem=typeof output==='string'?
    {id,tool:'text',x,y,text:parts?.text || tr('互动练习'),...(code && {milesExercise:code}),width:Math.max(96,Math.min(680,(w-100)/camera.zoom)),size:nearest?.size??size,color:nearest?.color??color}:
    {...output,id,x,y};
  const {right,bottom}=outputBounds(item),width=right-x,height=bottom-y;
  const visible=occupied.filter(box=>overlap(view,box));
  const below=visible.reduce((next,b)=>b.x<x+width+gap && b.right>x-gap?Math.max(next,b.bottom+gap):next,y);
  // Use room below visible content when it fits. Otherwise keep the same height on the canvas
  // and open a column beside the visible pages, even if the PDF has many more pages below.
  if(below+height+gap<=view.bottom && !occupied.some(b=>overlap(b,{x,y:below,right,bottom:below+height}))){
    return {...item,y:below};
  }
  let beside=x;
  for(const b of occupied.sort((a,b)=>a.x-b.x)){
    if(b.y<bottom+gap && b.bottom>y-gap && b.x<beside+width+gap && b.right>beside-gap)beside=b.right+gap;
  }
  return {...item,x:beside};
}

export function outputBounds(item:TextItem|DocumentItem):Box{
  if(item.tool==='text')return layoutText(item).box;
  const frames=pageFrames(item);
  return {x:item.x,y:item.y,right:Math.max(...frames.map(f=>f.box.right)),bottom:frames.at(-1)!.box.bottom};
}
