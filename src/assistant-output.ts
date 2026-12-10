import {renderedPage,sheetPages} from './sheet';
import {newId,overlap,type Box,type Camera,type Item} from './ink';
import {pageFrames,type DocumentItem} from './documents';
import type {Scene} from './scene';
import type {Proposal} from './assistant-artifacts';
import {fontFamily,type TextItem} from './text';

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

export function placeOutput(scene:Scene,camera:Camera,w:number,h:number,size:number,color:string,output:string|DocumentItem):Item{
  const view={x:camera.x,y:camera.y,right:camera.x+w/camera.zoom,bottom:camera.y+h/camera.zoom};
  let nearest:TextItem|undefined, distance=Infinity;
  const occupied:Box[]=[];
  for(const {stroke,box} of scene.entries.values()){
    occupied.push(box);
    if(stroke.tool==='text' && overlap(view,box)){
      const d=Math.hypot(box.x-(view.x+view.right)/2,box.y-(view.y+view.bottom)/2);
      if(d<distance){distance=d;nearest=stroke;}
    }
  }
  for(const doc of scene.documents.values())occupied.push(...pageFrames(doc).map(f=>f.box));
  const x= view.x+24/camera.zoom;
  let y=view.y+60/camera.zoom;
  const item:Item=typeof output==='string'?{id:newId(),tool:'text',x,y,text:output,width:Math.max(96,Math.min(680,(w-100)/camera.zoom)),size:nearest?.size??size,color:nearest?.color??color}:{...output,x,y};
  const width=item.tool==='document'?Math.max(...item.pages.map(p=>p.width)):item.width;
  // Append below occupied content in this column, including document pages outside the viewport.
  for(const b of occupied)if(b.x<x+width+12 && b.right>x-12 && b.bottom>=y)y=b.bottom+24;
  item.y=y;return item;
}
