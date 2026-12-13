import {strokeBounds,type Item} from '../src/ink/ink.ts';
import {isStroke,preserveErasures,transformInk} from '../src/ink/lasso.ts';
import {releaseNotes,releasePrefix} from './releases.ts';

// Release IDs survive reordering. Move handwritten annotations with the section
// containing their midpoint, keeping each stroke and its erasure masks together.
export function journalLayout(items:Item[]){
  const previous=new Map(items.map(item=>[item.id,item]));
  const positions=new Map(releaseNotes(true).map(item=>[item.id,item]));
  // An eraser can span two sections. Freeze its effect on each original line
  // before any section moves, so the relocated eraser cannot cut unrelated ink.
  const lines=items.filter(isStroke);
  const masks=lines.filter(s=>s.tool==='eraser').map(stroke=>({stroke,box:strokeBounds(stroke)}));
  const preserved=new Map(preserveErasures(lines.filter(s=>s.tool!=='eraser'),masks).map(s=>[s.id,s]));
  const offsets=new Map<string,number>();
  const sections:{top:number;dy:number}[]=[];
  for(const note of releaseNotes()){
    if(note.id===releasePrefix+'title' || !note.id.endsWith('-title'))continue;
    const title=previous.get(note.id);
    const bodyId=note.id.slice(0,-5)+'body';
    const body=previous.get(bodyId);
    if(!title && !body)continue;
    const old=positions.get(note.id)!;
    const y=title?.tool==='text'?title.y:body?.tool==='text'?body.y-(positions.get(bodyId)!.y-old.y):old.y;
    const dy=note.y-y;
    sections.push({top:y-8,dy});
    offsets.set(note.id,dy);offsets.set(bodyId,dy);
  }
  sections.sort((a,b)=>b.top-a.top);
  return (item:Item):Item=>{
    let dy=offsets.get(item.id);
    if(dy===undefined && !item.id.startsWith(releasePrefix)){
      const box=isStroke(item)?strokeBounds(item):undefined;
      const y=box?(box.y+box.bottom)/2:'y' in item?item.y:0;
      dy=sections.find(s=>s.top<=y)?.dy;
    }
    item=preserved.get(item.id)??item;
    if(!dy)return item;
    return isStroke(item)?transformInk([item],{x:0,y:dy,scale:1,anchor:{x:0,y:0}})[0]:{...item,y:item.y+dy};
  };
}
