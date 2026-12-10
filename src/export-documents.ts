import { drawStroke, overlap, strokeBounds, union, type Box, type Item } from './ink';
import { layoutText, paintText } from './text';
import { pageFrames, type DocumentItem } from './documents';
import { bitmap, imageOf } from './local-media';

function inkEntries(items:Item[]) {
  return items.flatMap(s=>s.tool==='document'?[]:[{s,box:s.tool==='text'?layoutText(s).box:strokeBounds(s)}]);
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
async function encoded(c:HTMLCanvasElement,format='image/png'):Promise<Uint8Array<ArrayBuffer>> {
  const blob=await new Promise<Blob>((resolve,reject)=>c.toBlob(blob=>blob?resolve(blob):reject(Error('无法生成页面')),format,.95));
  return new Uint8Array(await blob.arrayBuffer());
}
type Progress=(message:string)=>void;
export async function annotatedPdf(item:DocumentItem,items:Item[],progress:Progress) {
  const {PDFDocument,pushGraphicsState,popGraphicsState,concatTransformationMatrix}=await import('pdf-lib');
  const bytes=Uint8Array.from(atob(item.original!.split(',')[1]),ch=>ch.charCodeAt(0));
  const pdf=await PDFDocument.load(bytes);
  const pages=pdf.getPages(),ink=inkEntries(items);
  if(pages.length!==item.pages.length)throw Error('保存的页数与原 PDF 不符');
  for(const [i,{box,page}] of pageFrames(item).entries()){
    progress('正在导出 PDF · '+(i+1)+' / '+pages.length);
    if(!ink.some(entry=>entry.s.tool!=='eraser' && overlap(entry.box,box)))continue;
    const layer=inkLayer(box,ink);
    try{
      const image=await pdf.embedPng(await encoded(layer));
      pages[i].pushOperators(pushGraphicsState(),concatTransformationMatrix(...page.pdfMatrix!));
      pages[i].drawImage(image,{x:0,y:0,width:1,height:1});
      pages[i].pushOperators(popGraphicsState());
    }finally{layer.width=layer.height=1;}
  }
  return new Blob([new Uint8Array(await pdf.save())],{type:'application/pdf'});
}
export async function exportCanvas(items:Item[],format:'pdf'|'docx',progress:Progress) {
  const ink=inkEntries(items);
  const pages=items.flatMap(s=>s.tool==='document'?pageFrames(s):[]);
  let bounds:Box|undefined;
  for(const {box} of pages)bounds=union(bounds,box);
  for(const {s,box} of ink)if(s.tool!=='eraser')bounds=union(bounds,box);
  if(!bounds)throw Error('画布上还没有内容');
  const startX=Math.floor(bounds.x)-8,startY=Math.floor(bounds.y)-8;
  const w=Math.min(794,Math.ceil(bounds.right-startX)+8),h=Math.min(1123,Math.ceil(bounds.bottom-startY)+8);
  const cols=Math.ceil((bounds.right-startX+8)/w),rows=Math.ceil((bounds.bottom-startY+8)/h);
  if(cols*rows>240)throw Error('整张画布超过 240 页，请缩小内容分布范围');
  const pdf=format==='pdf'?await (await import('pdf-lib')).PDFDocument.create():null;
  const word=format==='docx'?await import('docx'):null;
  const paragraphs:import('docx').Paragraph[]=[];
  let bytes=0;
  for(let row=0;row<rows;row++)for(let col=0;col<cols;col++){
    progress('正在导出画布 · '+(row*cols+col+1)+' / '+rows*cols);
    const x=startX+col*w,y=startY+row*h,box={x,y,right:x+w,bottom:y+h};
    const inkCanvas=inkLayer(box,ink), c=bitmap(w,h,2.5),ctx=c.getContext('2d')!;
    try {
      ctx.fillStyle='white';ctx.fillRect(0,0,c.width,c.height);
      ctx.save();ctx.scale(c.width/w,c.height/h);ctx.translate(-x,-y);
      for(const frame of pages){
        if(overlap(frame.box,box))ctx.drawImage(await imageOf(frame.page.image),frame.box.x,frame.box.y,frame.page.width,frame.page.height);
      }
      ctx.restore();ctx.drawImage(inkCanvas,0,0);
      const data=await encoded(c,'image/jpeg');
      if((bytes+=data.length)>96*1024*1024)throw Error('导出文件过大，请分开导出');
      if(pdf){
        const page=pdf.addPage([w*.75,h*.75]);
        page.drawImage(await pdf.embedJpg(data),{x:0,y:0,width:w*.75,height:h*.75});
      }else if(word){
        paragraphs.push(new word.Paragraph({pageBreakBefore:paragraphs.length>0,
          spacing:{before:0,after:0,line:1,lineRule:word.LineRuleType.EXACT},
          children:[new word.ImageRun({data,type:'jpg',transformation:{width:w,height:h},
            floating:{horizontalPosition:{relative:word.HorizontalPositionRelativeFrom.PAGE,offset:0},verticalPosition:{relative:word.VerticalPositionRelativeFrom.PAGE,offset:0},wrap:{type:word.TextWrappingType.NONE}}})]}));
      }
    }finally{inkCanvas.width=inkCanvas.height=c.width=c.height=1;}
  }
  if(pdf)return new Blob([new Uint8Array(await pdf.save())],{type:'application/pdf'});
  const {Document,Packer}=word!;
  return Packer.toBlob(new Document({sections:[{properties:{page:{size:{width:w*15,height:h*15},
    margin:{top:0,bottom:0,left:0,right:0,header:0,footer:0}}},children:paragraphs}]}));
}
