import {tr} from '../locales/i18n.ts';
import {bitmap} from '../documents/local-media';
import {fontFamily} from './text';
import {validRows,type Rows,type Cell} from '../../shared/assistant-artifacts';
import {pageFrames,validDocument,type DocumentItem} from '../documents/documents';

export type Sheet=DocumentItem & {kind:'sheet';rows:Rows};
export const isSheet=(item:unknown):item is Sheet=>(item as DocumentItem)?.tool==='document' && (item as DocumentItem).kind==='sheet' && Array.isArray((item as Sheet).rows);

export function renderedPage(width:number,height:number,paint:(ctx:CanvasRenderingContext2D)=>void){
  const c=bitmap(width,height,2);
  try{
    const g=c.getContext('2d')!;g.scale(c.width/width,c.height/height);
    g.fillStyle='white';g.fillRect(0,0,width,height);paint(g);
    return {width,height,image:c.toDataURL('image/png')};
  }finally{c.width=c.height=1;}
}

function layout(rows:Rows){
  const measure=document.createElement('canvas').getContext('2d')!;
  measure.font='16px '+fontFamily;
  const cols=Math.max(...rows.map(r=>r.length));
  const widths=Array.from({length:cols},(_,i)=>Math.ceil(Math.min(260,Math.max(88,...rows.map(r=>measure.measureText(String(r[i]??'')).width+24)))));
  const width=widths.reduce((a,b)=>a+b);
  const wrapped=rows.map(row=>widths.map((w,col)=>{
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
  const pages:{indices:number[];height:number}[]=[];
  for(let start=0;start<wrapped.length;){
    const indices=start?[0]:[];let height=start?heights[0]:0;
    do{indices.push(start);height+=heights[start++];}while(start<heights.length && height+heights[start]<=920);
    pages.push({indices,height});
  }
  return {width,widths,wrapped,heights,pages};
}
const cache=new WeakMap<Rows,ReturnType<typeof layout>>();
export function sheetLayout(rows:Rows){
  let result=cache.get(rows);
  if(!result){result=layout(rows);cache.set(rows,result);}
  return result;
}
export function sheetPages(rows:Rows,scale=1){
  const {width,widths,wrapped,heights,pages}=sheetLayout(rows);
  return pages.map(({indices,height})=>{
    const page=renderedPage(width,height,g=>{
      let y=0;g.font='16px '+fontFamily;g.textBaseline='top';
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
    return {...page,width:width*scale,height:height*scale};
  });
}

export function updatedSheet(doc:Sheet,rows:Rows):Sheet{
  if(!validRows(rows))throw Error(tr("表格支持 1 至 60 行、最多 12 列，每格最多 240 个字符"));
  const scale=doc.pages[0].width/sheetLayout(doc.rows).width;
  const next={...doc,rows,pages:sheetPages(rows,scale)};
  if(!validDocument(next))throw Error(tr("表格超过画板容量，请减少内容后再试"));
  return next;
}
export function cellValue(text:string,prior:Cell|undefined):Cell {
  if(prior!==undefined && String(prior)===text)return prior;
  const n=Number(text);
  return /^[+-]?(?:0|[1-9]\d*)(?:\.\d+)?(?:e[+-]?\d+)?$/i.test(text) && Number.isFinite(n) &&
    (!Number.isInteger(n) || Number.isSafeInteger(n))?n:text;
}
export function sheetCells(doc:Sheet){
  const layout=sheetLayout(doc.rows),frames=pageFrames(doc);
  return layout.pages.flatMap(({indices,height},page)=>{
    const frame=frames[page];if(!frame)return [];
    const sx=frame.page.width/layout.width,sy=frame.page.height/height;
    let y=frame.rect.y;
    return indices.flatMap(row=>{
      const h=layout.heights[row]*sy,top=y;y+=h;let x=frame.rect.x;
      return layout.widths.map((width,col)=>{
        const left=x;x+=width*sx;
        return {row,col,page,x:left,y:top,right:x,bottom:y};
      });
    });
  });
}
