import { raster, rasterContext, type RasterContext } from './render/raster.ts';
import type { Box, Camera } from './ink';
import {rotateCanvas,rotatedBounds} from './rotation.ts';

export type TextItem = {id:string; tool:'text'; x:number; y:number; width:number; size:number; color:string; text:string; rotation?:number};
export const fontFamily='-apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif';
export const validColor=(v:unknown):v is string=>typeof v==='string' && /^#[0-9a-f]{6}$/i.test(v);
const layouts=new WeakMap<TextItem,{lines:string[];box:Box}>();
let measure:RasterContext;
export function layoutText(s:TextItem) {
  const cached=layouts.get(s);
  if(cached)return cached;
  measure??=rasterContext(raster());
  measure.font=s.size+'px '+fontFamily;
  const lines:string[]=[];
  let max=0;
  for(const paragraph of s.text.split('\n')){
    let row='',width=0;
    for(const ch of paragraph){
      const w=measure.measureText(ch).width;
      if(row && width+w>s.width){lines.push(row);max=Math.max(max,width);row='';width=0;}
      row+=ch;width+=w;
    }
    lines.push(row);max=Math.max(max,width);
  }
  const box={x:s.x-2,y:s.y-2,right:s.x+Math.max(8,max)+3,bottom:s.y+lines.length*s.size*1.5+2};
  const layout={lines,box};layouts.set(s,layout);return layout;
}
export function textBounds(s:TextItem):Box {
  return rotatedBounds(s,layoutText(s).box);
}
export function paintText(ctx:RasterContext,s:TextItem) {
  const rotation=s.rotation??0;
  if(rotation){
    ctx.save();rotateCanvas(ctx,s);
  }
  ctx.globalCompositeOperation='source-over';ctx.globalAlpha=1;ctx.fillStyle=s.color;
  ctx.font=s.size+'px '+fontFamily;ctx.textBaseline='middle';
  const line=s.size*1.5;
  layoutText(s).lines.forEach((row,i)=>ctx.fillText(row,s.x,s.y+(i+.5)*line));
  if(rotation)ctx.restore();
}

// Reveal the already composited ink and text. A separate paper cover leaves ink, hit testing and cached tiles alone.
export function revealNotes(canvas:HTMLCanvasElement,notes:TextItem[],camera:Camera,done:()=>void) {
  if(matchMedia('(prefers-reduced-motion: reduce)').matches){done();return ()=>{};}
  const rows:{top:number;bottom:number;stops:number[]}[]=[];
  const {zoom}=camera, height=canvas.clientHeight;
  for(const s of notes){
    if(s.rotation)continue;
    const lines=layoutText(s).lines;measure.font=s.size+'px '+fontFamily;
    lines.forEach((line,i)=>{
      const top=(s.y+i*s.size*1.5-camera.y)*zoom,bottom=top+s.size*1.5*zoom;
      if(!line || bottom<0 || top>height)return;
      let x=(s.x-camera.x)*zoom;
      const stops=Array.from(line,ch=>x+=measure.measureText(ch).width*zoom);
      rows.push({top,bottom,stops});
    });
  }
  rows.sort((a,b)=>a.top-b.top);
  const total=rows.reduce((sum,row)=>sum+row.stops.length,0);
  if(!total){done();return ()=>{};}
  let frame=0,start:number|undefined;
  const cover=document.createElement('div');cover.className='type-reveal';cover.setAttribute('aria-hidden','true');canvas.after(cover);
  const finish=()=>{cancelAnimationFrame(frame);cover.remove();done();};
  const tick=(time:number)=>{
    start??=performance.now();
    let n=Math.floor(Math.max(0,time-start)*total/1000);
    for(const row of rows){
      if(n<row.stops.length){
        const x=n ? row.stops[n-1]+1 : 0;
        cover.style.clipPath='polygon('+x+'px '+row.top+'px,100% '+row.top+'px,100% 100%,0 100%,0 '+row.bottom+'px,'+x+'px '+row.bottom+'px)';
        frame=requestAnimationFrame(tick);return;
      }
      n-=row.stops.length;
    }
    finish();
  };
  frame=requestAnimationFrame(tick);return finish;
}
