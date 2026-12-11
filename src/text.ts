import { raster, rasterContext, type RasterContext } from './render/raster.ts';
import type { Box, Camera } from './ink';
import {rotateCanvas,rotatedBounds} from './rotation.ts';
import {canvasMath} from './canvas-math.ts';
import {mathSpans} from './math-syntax.ts';
import type {Box as Formula} from 'katex-canvas';

export type TextItem = {id:string; tool:'text'; x:number; y:number; width:number; size:number; color:string; text:string; rotation?:number};
export const fontFamily='-apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif';
export const validColor=(v:unknown):v is string=>typeof v==='string' && /^#[0-9a-f]{6}$/i.test(v);
type Run={x:number;text:string}|{x:number;formula:Formula};
type Row={top:number;bottom:number;baseline:number;middle:number;runs:Run[]};
const layouts=new WeakMap<TextItem,{rows:Row[];box:Box;renderer:typeof canvasMath}>();
let measure:RasterContext;
export function layoutText(s:TextItem) {
  const cached=layouts.get(s);
  if(cached && cached.renderer===canvasMath)return cached;
  const layout=arrange(s,canvasMath);
  layouts.set(s,layout);return layout;
}

export function editorHeight(s:TextItem) {
  return arrange(s,undefined).box.bottom-s.y;
}

function arrange(s:TextItem,renderer:typeof canvasMath) {
  measure??=rasterContext(raster());
  measure.font=s.size+'px '+fontFamily;
  const rows:Row[]=[],line=s.size*1.5;
  const metrics=measure.measureText('Mg');
  const offset=((metrics.fontBoundingBoxAscent??0)-(metrics.fontBoundingBoxDescent??0))/2;
  const ascent=line/2+offset,descent=line-ascent;
  let runs:Run[]=[],width=0,max=0,top=0,above=ascent,below=descent,afterDisplay=false;
  function endRow(){
    const bottom=top+above+below,baseline=top+above;
    rows.push({top,bottom,baseline,middle:baseline-offset,runs});
    top=bottom;max=Math.max(max,width);width=0;above=ascent;below=descent;runs=[];
  }
  function plain(source:string){
    for(const ch of source){
      if(ch==='\n'){
        if(!afterDisplay)endRow();
        afterDisplay=false;continue;
      }
      afterDisplay=false;
      const w=measure.measureText(ch).width;
      if(runs.length && width+w>s.width)endRow();
      const last=runs.at(-1);
      if(last && 'text' in last)last.text+=ch;
      else runs.push({x:width,text:ch});
      width+=w;
    }
  }
  let from=0;
  if(renderer)for(const {tex,start,end,display} of mathSpans(s.text)){
    const formula=renderer.typeset(measure,tex,s.size,display);
    if(!formula)continue;
    plain(s.text.slice(from,start));from=end;
    if(runs.length && (display || width+formula.width>s.width))endRow();
    runs.push({x:width,formula});width+=formula.width;
    const pad=display?s.size*.25:1;
    above=Math.max(above,formula.height+pad);below=Math.max(below,formula.depth+pad);
    afterDisplay=display;
    if(display)endRow();
  }
  plain(s.text.slice(from));
  if(!afterDisplay || !rows.length)endRow();
  const box={x:s.x-2,y:s.y-2,right:s.x+Math.max(8,max)+3,bottom:s.y+top+2};
  return {rows,box,renderer};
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
  for(const row of layoutText(s).rows)for(const run of row.runs){
    if('text' in run)ctx.fillText(run.text,s.x+run.x,s.y+row.middle);
    else canvasMath?.render(ctx,run.formula,s.x+run.x,s.y+row.baseline);
  }
  if(rotation)ctx.restore();
}

// Reveal the already composited ink and text. A separate paper cover leaves ink, hit testing and cached tiles alone.
export function revealNotes(canvas:HTMLCanvasElement,notes:TextItem[],camera:Camera,done:()=>void) {
  if(matchMedia('(prefers-reduced-motion: reduce)').matches){done();return ()=>{};}
  const rows:{top:number;bottom:number;stops:number[]}[]=[];
  const {zoom}=camera, height=canvas.clientHeight;
  for(const s of notes){
    if(s.rotation)continue;
    const layout=layoutText(s);measure.font=s.size+'px '+fontFamily;
    for(const row of layout.rows){
      const top=(s.y+row.top-camera.y)*zoom,bottom=(s.y+row.bottom-camera.y)*zoom;
      if(!row.runs.length || bottom<0 || top>height)continue;
      const stops=row.runs.flatMap(run=>{
        let x=(s.x+run.x-camera.x)*zoom;
        return 'text' in run?Array.from(run.text,ch=>x+=measure.measureText(ch).width*zoom):[x+run.formula.width*zoom];
      });
      rows.push({top,bottom,stops});
    }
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
