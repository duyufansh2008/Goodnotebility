import {parse} from '@plist/binary.parse';
import {openZip} from './document-zip';
import {localFileLimit} from './documents';
import {importDocument} from './local-media';
import {newId,validateBackup,type Item,type Stroke} from '../ink/ink';
import {tr} from '../locales/i18n';

const invalid=()=>Error(tr('无法读取此笔记，请尝试 PDF 备份'));
const oversized=()=>Error(tr('笔记过大，请拆分后导入'));

// Session.plist is an NSKeyedArchiver object table. Read only the numeric
// buffers, without instantiating any classes named by the archive.
function curves(bytes:Uint8Array){
  const archive=parse(bytes.buffer as ArrayBuffer) as unknown as {$objects:Record<string,unknown>[]};
  if(!Array.isArray(archive?.$objects))throw invalid();
  const strokes:Stroke[]=[];
  let count=0,width=574;
  for(const row of archive.$objects){
    if(!row || typeof row!=='object')continue;
    const paper=Number(row.pageWidthInDocumentCoordsKey);
    if(paper>=100 && paper<=32768)width=paper;
    if(!('curvespoints' in row))continue;
    function data(key:string){
      const value=row[key];
      if(!(value instanceof ArrayBuffer))throw invalid();
      return new DataView(value);
    }
    const points=data('curvespoints'),sizes=data('curvesnumpoints'),colors=data('curvescolors'),pens=data('curveswidth');
    if(points.byteLength%8 || sizes.byteLength%4 || pens.byteLength!==sizes.byteLength || colors.byteLength!==sizes.byteLength)throw invalid();
    count+=points.byteLength/8;
    if(count>1500000 || strokes.length+sizes.byteLength/4>100000)throw oversized();
    let offset=0;
    for(let i=0;i<sizes.byteLength;i+=4){
      const n=sizes.getUint32(i,true),size=pens.getFloat32(i,true);
      if(!n || offset+n*8>points.byteLength || !Number.isFinite(size) || size<=0)throw invalid();
      // Very light ink on the original dark paper needs contrast on a white board.
      const rgb=[0,1,2].map(k=>colors.getUint8(i+k));
      const color=rgb.every(c=>c>235)?'#20242a':'#'+rgb.map(c=>c.toString(16).padStart(2,'0')).join('');
      const stroke:Stroke={id:newId(),tool:colors.getUint8(i+3)<200?'marker':'pencil',
        color,size:Math.min(48,Math.max(.6,size)),angle:0,points:[]};
      for(let j=0;j<n;j++,offset+=8){
        stroke.points.push({x:points.getFloat32(offset,true),y:points.getFloat32(offset+4,true),
          p:.6,t:j*8,alt:Math.PI/2,az:0,roll:0});
      }
      strokes.push(stroke);
    }
    if(offset!==points.byteLength)throw invalid();
  }
  return {strokes,width};
}

export async function noteItems(file:File,progress:(message:string)=>void){
  if(/\.pdf$/i.test(file.name))return [await importDocument(file,progress)];
  const {zip,read}=await openZip(file,invalid,oversized);
  const sessions=zip.file(/(^|\/)Session\.plist$/i);
  if(sessions.length!==1)throw invalid();
  const {strokes,width}=curves(await read(sessions[0].name,48*1024*1024));
  const items:Item[]=[];
  const pdfs=zip.file(/\.pdf$/i);
  if(pdfs.length>1)throw invalid();
  if(pdfs.length){
    const bytes=await read(pdfs[0].name,localFileLimit);
    const pdf=await importDocument(new File([bytes],file.name.replace(/\.note$/i,'.pdf'),{type:'application/pdf'}),progress);
    const scale=pdf.pages[0].width/width;
    for(const stroke of strokes){
      stroke.size*=scale;
      for(const p of stroke.points){
        p.x*=scale;p.y*=scale;
        p.y+=16*Math.min(pdf.pages.length-1,Math.max(0,Math.floor(p.y/pdf.pages[0].height)));
      }
    }
    items.push(pdf);
  }
  if(!items.length && !strokes.length)throw invalid();
  return validateBackup({format:'miles-write',version:4,strokes:items.concat(strokes)});
}
