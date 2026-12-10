import {bitmap} from './local-media';
import {newId,overlap,type Box,type Camera,type Item} from './ink';
import {pageFrames,type DocumentPage,type DocumentItem} from './documents';
import type {Scene} from './scene';
import type {Proposal} from './assistant-artifacts';
import {fontFamily,type TextItem} from './text';

export function artifactDocument(p:Extract<Proposal,{kind:'diagram'|'sheet'}>):DocumentItem {
  const pages:DocumentPage[]=[];
  function page(width:number,height:number,paint:(ctx:CanvasRenderingContext2D)=>void){
    const c=bitmap(width,height,2);
    try{
      const g=c.getContext('2d')!;g.scale(c.width/width,c.height/height);
      g.fillStyle='white';g.fillRect(0,0,width,height);paint(g);
      pages.push({width,height,image:c.toDataURL('image/png')});
    }finally{c.width=c.height=1;}
  }
  if(p.kind==='diagram'){
    page(640,400,g=>{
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
    });
  }else{
    const measure=document.createElement('canvas').getContext('2d')!;
    measure.font='16px '+fontFamily;
    const cols=Math.max(...p.rows.map(r=>r.length));
    const widths=Array.from({length:cols},(_,i)=>Math.ceil(Math.min(260,Math.max(88,...p.rows.map(r=>measure.measureText(String(r[i]??'')).width+24)))));
    const width=widths.reduce((a,b)=>a+b);
    const wrapped=p.rows.map(row=>widths.map((w,col)=>{
      const lines:string[]=[];
      for(const paragraph of String(row[col]??'').split('\n')){
        let line='';
        for(const c of paragraph){
          if(line && measure.measureText(line+c).width>w-24){lines.push(line);line='';}
          line+=c;
        }
        lines.push(line);
      }
      return lines;
    }));
    const heights=wrapped.map(row=>Math.max(...row.map(cell=>cell.length))*21+14);
    for(let start=0;start<wrapped.length;){
      const indices=start?[0]:[];let height=start?heights[0]:0;
      do{indices.push(start);height+=heights[start++];}while(start<heights.length && height+heights[start]<=920);
      page(width,height,g=>{
        let y=0;g.font=measure.font;g.textBaseline='top';
        for(const index of indices){
          let x=0;const h=heights[index];
          wrapped[index].forEach((cell,col)=>{
            const w=widths[col];
            g.fillStyle=index===0?'#e6edf0':index%2?'#ffffff':'#f6f7f6';g.fillRect(x,y,w,h);
            g.strokeStyle='#c8d1d2';g.strokeRect(x+.5,y+.5,w-1,h-1);g.fillStyle='#263238';
            cell.forEach((line,i)=>g.fillText(line,x+12,y+7+i*21));x+=w;
          });y+=h;
        }
      });
    }
  }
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
