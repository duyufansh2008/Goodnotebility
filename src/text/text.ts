import {displayedText} from '../locales/journal-language.ts';
import { raster, rasterContext, type RasterContext } from '../render/raster.ts';
import type { Box, Camera } from '../ink/ink';
import {rotateCanvas,rotatedBounds} from '../canvas/rotation.ts';
import {canvasMath} from './canvas-math.ts';
import {richBlocks,type Span} from './rich-text.ts';
import type {Box as Formula} from 'katex-canvas';

export type TextItem = {id:string; tool:'text'; x:number; y:number; width:number; size:number; color:string; text:string; rotation?:number; milesExercise?:string};
export const fontFamily='-apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif';
export const validColor=(v:unknown):v is string=>typeof v==='string' && /^#[0-9a-f]{6}$/i.test(v);
type Run={x:number;width:number;font:string;span:Span;formula?:Formula};
type Row={top:number;bottom:number;baseline:number;middle:number;runs:Run[];width:number;size:number};
type Frame={x:number;y:number;width:number;height:number;kind:'cell'|'header'|'quote'|'code'|'rule'};
const layouts=new WeakMap<TextItem,ReturnType<typeof arrange>>();
let measure:RasterContext;
function font(span:Partial<Span>,size:number){
  return (span.italic?'italic ':'')+(span.bold?'bold ':'')+size+'px '+(span.code?'ui-monospace,monospace':fontFamily);
}
function lines(spans:Span[],size:number,limit:number,renderer:typeof canvasMath){
  measure??=rasterContext(raster());
  measure.font=font({},size);measure.textBaseline='alphabetic';
  const metrics=measure.measureText('Mg');
  const offset=((metrics.fontBoundingBoxAscent??0)-(metrics.fontBoundingBoxDescent??0))/2;
  const ascent=size*.75+offset,descent=size*.75-offset;
  const rows:Row[]=[];
  let width=0,height=0,max=0,runs:Run[]=[],above=ascent,below=descent,afterDisplay=false;
  function endRow(){
    const baseline=height+above,bottom=baseline+below;
    rows.push({top:height,bottom,baseline,middle:baseline-offset,runs,width,size});
    max=Math.max(max,width);height=bottom;above=ascent;below=descent;width=0;runs=[];
  }
  for(const span of spans){
    const face=font(span,size), math=span.math;
    if(math && renderer){
      const formula=renderer.typeset(measure,math.tex,size,math.display);
      if(formula){
        if(runs.length && (math.display || width+formula.width>limit))endRow();
        runs.push({x:width,width:formula.width,span,font:face,formula});width+=formula.width;
        const pad=math.display?size*.25:1;
        above=Math.max(above,formula.height+pad);below=Math.max(below,formula.depth+pad);
        afterDisplay=math.display;if(afterDisplay)endRow();
        continue;
      }
    }
    measure.font=face;
    let run:Run|undefined;
    for(const ch of span.text){
      if(ch==='\n'){
        if(!afterDisplay)endRow();
        afterDisplay=false;run=undefined;continue;
      }
      afterDisplay=false;
      const advance=measure.measureText(ch).width;
      if(runs.length && width+advance>limit){endRow();run=undefined;}
      if(!run){run={x:width,width:0,span:{...span,text:''},font:face};runs.push(run);}
      run.span.text+=ch;run.width+=advance;width+=advance;
    }
  }
  if(!afterDisplay || !rows.length)endRow();
  return {rows,height,width:max};
}
export function editorHeight(s:TextItem){
  return lines([{text:s.text}],s.size,s.width,undefined).height+2;
}
function arrange(s:TextItem,renderer:typeof canvasMath){
  const rows:Row[]=[],frames:Frame[]=[];
  let top=0,right=0;
  function place(part:ReturnType<typeof lines>,x:number,y:number,align:string|null=null,column=0){
    for(const row of part.rows){
      const shift=x+(align==='right'?column-row.width:align==='center'?(column-row.width)/2:0);
      for(const run of row.runs)run.x+=shift;
      right=Math.max(right,shift+row.width);
      rows.push({...row,top:row.top+y,bottom:row.bottom+y,baseline:row.baseline+y,middle:row.middle+y});
    }
  }
  for(const block of richBlocks(displayedText(s))){
    const indent=Math.min(s.width*.35,block.depth*s.size*.75);
    if(top)top+=s.size*.25;
    if(block.kind==='table'){
      const cols=block.rows[0].length,pad=s.size*.32;
      const column=Math.max(s.size*2.5,(s.width-indent)/cols),inner=column-pad*2;
      // A long formula stays intact. All rows share the resulting column widths.
      const widths=Array<number>(cols).fill(column);
      const cells=block.rows.map(row=>row.map((spans,i)=>{
        const cell=lines(spans,s.size,inner,renderer);
        widths[i]=Math.max(widths[i],cell.width+pad*2);return cell;
      }));
      cells.forEach((row,r)=>{
        const height=row.reduce((h,c)=>Math.max(h,c.height),0)+pad*2;
        let x=indent;
        row.forEach((cell,i)=>{
          place(cell,x+pad,top+pad,block.align[i],widths[i]-pad*2);
          frames.push({kind:r?'cell':'header',x,y:top,width:widths[i],height});x+=widths[i];
        });
        right=Math.max(right,x);top+=height;
      });
    }else if(block.kind==='rule'){
      frames.push({kind:'rule',x:indent,y:top+s.size*.4,width:s.width-indent,height:1});right=Math.max(right,s.width);top+=s.size*.8;
    }else{
      const size=s.size*(block.heading===1?1.32:block.heading?1.14:1);
      const x=indent+(block.quote || block.code?s.size*.45:0);
      const part=lines(block.spans,size,Math.max(size,s.width-x),renderer);
      if(block.quote || block.code)frames.push({kind:block.quote?'quote':'code',x:indent,y:top,width:block.quote?2:part.width+s.size*.9,height:part.height});
      place(part,x,top);top+=part.height;
      if(block.code)right=Math.max(right,x+part.width+s.size*.45);
    }
  }
  const box={x:s.x-2,y:s.y-2,right:s.x+Math.max(8,right)+3,bottom:s.y+Math.max(s.size*1.5,top)+2};
  return {rows,frames,box,renderer};
}
export function layoutText(s:TextItem){
  const cached=layouts.get(s);
  if(cached && cached.renderer===canvasMath)return cached;
  const layout=arrange(s,canvasMath);layouts.set(s,layout);return layout;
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
  const layout=layoutText(s);
  ctx.save();ctx.translate(s.x,s.y);ctx.textBaseline='middle';
  ctx.lineWidth=Math.max(.65,s.size*.045);
  for(const f of layout.frames){
    ctx.fillStyle=f.kind==='rule' || f.kind==='quote'?'#8994a3':'#7586991c';
    if(f.kind!=='cell')ctx.fillRect(f.x,f.y,f.width,f.height);
    if(f.kind==='cell' || f.kind==='header'){
      ctx.strokeStyle='#8994a385';ctx.strokeRect(f.x,f.y,f.width,f.height);
    }
  }
  for(const row of layout.rows)for(const run of row.runs){
    ctx.fillStyle=run.span.href?'#255b81':s.color;
    if(run.formula)canvasMath?.render(ctx,run.formula,run.x,row.baseline);
    else{
      ctx.font=run.font;ctx.fillText(run.span.text,run.x,row.middle);
      if(run.span.strike || run.span.href)ctx.fillRect(run.x,run.span.strike?row.middle:row.baseline+1,run.width,Math.max(1,row.size*.06));
    }
  }
  ctx.restore();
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
        measure.font=run.font;
        return run.formula?[x+run.width*zoom]:Array.from(run.span.text,ch=>x+=measure.measureText(ch).width*zoom);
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
