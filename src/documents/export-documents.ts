import {tr} from '../locales/i18n.ts';
import {drawPageMarks,pageMarks} from './pdf-ink';
import {Scene} from '../canvas/scene';
import { comparePaint, drawStroke, overlap, strokeBounds, type Box, type Item, type Stroke } from '../ink/ink';
import { textBounds, paintText } from '../text/text';
import { pageFrames, type PageFrame, type DocumentItem } from './documents';
import { bitmap,fileBytes } from './local-media';
import { prepareMath } from '../text/canvas-math';

function inkEntries(items:Item[]) {
  return [...items].sort(comparePaint).flatMap(s=>s.tool==='document'?[]:[{s,box:s.tool==='text'?textBounds(s):strokeBounds(s)}]);
}
type Ink=ReturnType<typeof inkEntries>;
function inkLayer(box:Box,ink:Ink) {
  const width=box.right-box.x,height=box.bottom-box.y;
  const c=bitmap(width,height,2.5),ctx=c.getContext('2d')!;
  ctx.scale(c.width/width,c.height/height);ctx.translate(-box.x,-box.y);
  for(const {s,box:bounds} of ink){
    if(!overlap(bounds,box))continue;
    if(s.tool==='text')paintText(ctx,s);else drawStroke(ctx,s);
  }
  return c;
}
export function pageInkLayer(scene:Scene,item:DocumentItem,frame:PageFrame,strokes?:Stroke[]){
  const {box}=frame;
  const ink=item.pdfMode==='flip'?[]:inkEntries(scene.inBox(box).map(e=>e.stroke));
  if(!strokes?.length && !ink.some(entry=>entry.s.tool!=='eraser' && overlap(entry.box,box)))return;
  const layer=ink.length?inkLayer(box,ink):document.createElement('canvas');
  if(strokes?.length){
    const overlay=ink.length?document.createElement('canvas'):layer;
    drawPageMarks(overlay,frame,strokes,2.5);
    if(overlay!==layer){
      const ctx=layer.getContext('2d')!;
      ctx.resetTransform();
      ctx.globalAlpha=1;
      ctx.globalCompositeOperation='source-over';
      ctx.drawImage(overlay,0,0,layer.width,layer.height);
      overlay.width=overlay.height=1;
    }
  }
  return layer;
}
async function encoded(c:HTMLCanvasElement):Promise<Uint8Array<ArrayBuffer>> {
  const blob=await new Promise<Blob>((resolve,reject)=>c.toBlob(blob=>blob?resolve(blob):reject(Error(tr("无法生成页面"))),'image/png'));
  return new Uint8Array(await blob.arrayBuffer());
}
type Progress=(message:string)=>void;
export async function annotatedPdf(item:DocumentItem,items:Item[],progress:Progress) {
  const {PDFDocument,pushGraphicsState,popGraphicsState,concatTransformationMatrix}=await import('pdf-lib');
  await prepareMath(items)?.catch(()=>{});
  const bytes=fileBytes(item.original!);
  const pdf=await PDFDocument.load(bytes);
  const pages=pdf.getPages(),scene=new Scene();
  for(const item of items)if(item.tool!=='document')scene.set(item,true);
  if(pages.length!==item.pages.length)throw Error(tr("保存的页数与原 PDF 不符"));
  const marks=pageMarks(scene.bookInk.values());
  for(const frame of pageFrames(item)){
    const {index:i,page}=frame;
    progress(tr("正在导出 PDF · ")+(i+1)+' / '+pages.length);
    const layer=pageInkLayer(scene,item,frame,marks.get(item.id+'-'+i));
    if(!layer)continue;
    try{
      const image=await pdf.embedPng(await encoded(layer));
      pages[i].pushOperators(pushGraphicsState(),concatTransformationMatrix(...page.pdfMatrix!));
      pages[i].drawImage(image,{x:0,y:0,width:1,height:1});
      pages[i].pushOperators(popGraphicsState());
    }finally{layer.width=layer.height=1;}
  }
  return new Blob([new Uint8Array(await pdf.save())],{type:'application/pdf'});
}
