import {pageFrames} from './documents';
import {type Box,type Item} from './ink';
import {isSheet,sheetLayout,type Sheet} from './sheet';
import {layoutText,type TextItem} from './text';

export type Block=TextItem|Sheet;
export const editableBlock=(item:Item|undefined):item is Block=>item?.tool==='text' || isSheet(item);
export const contains=(box:Box,x:number,y:number,pad=0)=>x>=box.x-pad && x<=box.right+pad && y>=box.y-pad && y<=box.bottom+pad;
export function blockBox(block:Block):Box{
  if(block.tool==='text')return layoutText(block).box;
  const frames=pageFrames(block);
  return {x:block.x,y:block.y,right:Math.max(...frames.map(f=>f.box.right)),bottom:frames.at(-1)!.box.bottom};
}
export function resizeBlock(block:Block,factor:number):Block{
  if(!Number.isFinite(factor))return block;
  if(block.tool==='text'){
    const k=Math.max(8/block.size,32/block.width,Math.min(factor,96/block.size,4096/block.width));
    return k===1?block:{...block,size:block.size*k,width:block.width*k};
  }
  const natural=sheetLayout(block.rows).width,scale=block.pages[0].width/natural;
  const maxSide=Math.max(...block.pages.map(p=>Math.max(p.width,p.height)));
  const k=Math.max(.25/scale,Math.min(factor,4/scale,32768/maxSide));
  return k===1?block:{...block,pages:block.pages.map(p=>({...p,width:p.width*k,height:p.height*k}))};
}

export function sameBlock(a:Block,b:Block){
  if(a.id!==b.id || a.x!==b.x || a.y!==b.y)return false;
  if(a.tool==='text' && b.tool==='text')return a.text===b.text && a.size===b.size && a.width===b.width && a.color===b.color;
  return isSheet(a) && isSheet(b) && a.name===b.name && a.pages.length===b.pages.length &&
    a.pages.every((p,i)=>p.width===b.pages[i].width && p.height===b.pages[i].height) &&
    JSON.stringify(a.rows)===JSON.stringify(b.rows);
}
