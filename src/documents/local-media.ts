import {tr} from '../locales/i18n.ts';
import { localFileLimit, localFileLimitMiB, pageLimit, previewLimit, type DocumentItem, type DocumentPage } from './documents';
import { newId } from '../ink/ink';

export function readData(blob:Blob):Promise<string> {
  return new Promise((resolve,reject)=>{
    const reader=new FileReader();
    reader.onload=()=>resolve(String(reader.result));reader.onerror=()=>reject(reader.error);
    reader.readAsDataURL(blob);
  });
}
export function fileBytes(original:string):Uint8Array<ArrayBuffer>{
  const encoded=original.slice(original.indexOf(',')+1);
  const native=Uint8Array as Uint8ArrayConstructor & {fromBase64?:(value:string)=>Uint8Array<ArrayBuffer>};
  if(native.fromBase64)return native.fromBase64(encoded);
  const binary=atob(encoded),bytes=new Uint8Array(binary.length);
  for(let i=0;i<bytes.length;i++)bytes[i]=binary.charCodeAt(i);
  return bytes;
}
export async function imageOf(data:string) {
  const image=new Image();
  image.src=data;
  await image.decode();
  return image;
}
export function bitmap(width:number,height:number,density=2) {
  const scale=Math.min(density,3072/Math.max(width,height),Math.sqrt(3600000/(width*height)));
  const c=document.createElement('canvas');
  c.width=Math.max(1,Math.round(width*scale));c.height=Math.max(1,Math.round(height*scale));
  return c;
}
function textPages(text:string) {
  if(text.length>300000)throw Error(tr("文本超过 30 万字，请分开导入"));
  const width=680,height=940,c=bitmap(width,height,1.5),ctx=c.getContext('2d')!;
  const pages:DocumentPage[]=[];
  ctx.scale(c.width/width,c.height/height);ctx.font='19px sans-serif';ctx.textBaseline='top';
  function clear(){ctx.fillStyle='white';ctx.fillRect(0,0,width,height);ctx.fillStyle='#1d2128';}
  function save(){
    if(pages.length===pageLimit)throw Error(tr("文档超过 ")+pageLimit+tr(" 页"));
    pages.push({width,height,image:c.toDataURL('image/png')});
  }
  let y=45;
  function line(value:string){
    if(y>height-65){save();clear();y=45;}
    ctx.fillText(value,44,y);y+=29;
  }
  try {
    clear();
    for(const paragraph of text.replace(/\r\n?/g,'\n').split('\n')){
      let row='',w=0;
      for(const ch of paragraph.replace(/\t/g,'    ')){
        const advance=ctx.measureText(ch).width;
        if(row && w+advance>width-88){line(row);row='';w=0;}
        row+=ch;w+=advance;
      }
      line(row);
    }
    save();return pages;
  } finally {c.width=c.height=1;}
}
export async function importDocument(file:File, progress:(value:string)=>void,preview=false):Promise<DocumentItem>{
  if(!file.size)throw Error(tr("请选择非空文件"));
  if(file.size>localFileLimit)throw Error(tr("文件超过 ")+localFileLimitMiB+tr(" MB，请拆分后导入"));
  const name=file.name.slice(0,255),ext=file.name.split('.').pop()?.toLowerCase();
  const item:DocumentItem={id:newId(),tool:'document',kind:'image',name:name || (file.type==='application/pdf'?tr("未命名.pdf"):tr("未命名")),x:0,y:0,pages:[]};
  if(ext==='pdf' || file.type==='application/pdf'){
    item.kind='pdf';
    const {pdfPages}=await import('./pdf-import');
    item.pages=await pdfPages(file,progress,preview);
    if(!preview)item.original=await readData(new Blob([file],{type:'application/pdf'}));
  } else if(!preview && (ext==='epub' || file.type==='application/epub+zip')){
    item.kind='epub';
    const {bookCover}=await import('./epub');
    item.pages=[await bookCover(file)];
  } else if(!preview && (/^(mp4|m4v|mov|webm|ogv)$/.test(ext||'') || file.type.startsWith('video/'))){
    const {videoPage}=await import('./video');
    const {page,type}=await videoPage(file);
    item.kind='video';item.videoType=type;item.pages=[page];
  } else if(ext==='docx' || file.type==='application/vnd.openxmlformats-officedocument.wordprocessingml.document'){
    item.kind='word';
    const {wordPages}=await import('./word-import');
    item.pages=await wordPages(file,progress,preview);
  } else if(ext==='ppt' || ext==='pptx' || file.type==='application/vnd.ms-powerpoint' ||
      file.type==='application/vnd.openxmlformats-officedocument.presentationml.presentation'){
    item.kind='presentation';
    const {presentationPages}=await import('./presentation-import');
    item.pages=await presentationPages(file,progress,preview);
  } else if(ext==='txt' || file.type==='text/plain'){
    if(file.size>1200000)throw Error(tr("文本过长，请分开导入"));
    item.kind='text';item.pages=textPages(preview?(await file.text()).slice(0,5000):await file.text());
  } else if(/^(png|jpe?g|webp|avif|gif|heic|heif|bmp)$/.test(ext || '') || /^image\/(jpeg|png|webp|avif|gif|heic|heif|bmp)$/.test(file.type)){
    let image:HTMLImageElement;
    try{image=await imageOf(await readData(file));}catch{throw Error(tr("浏览器无法解码此照片，请转存为 JPEG 或 PNG"));}
    const k=Math.min(1,900/image.naturalWidth,1280/image.naturalHeight);
    const width=image.naturalWidth*k,height=image.naturalHeight*k;
    const c=bitmap(width,height,1/k);
    try {
      c.getContext('2d')!.drawImage(image,0,0,c.width,c.height);
      item.pages=[{width,height,image:c.toDataURL(/jpe?g|heic|heif/i.test(file.type || name)?'image/jpeg':'image/png',.95)}];
    } finally {c.width=c.height=1;}
  } else throw Error(preview?tr("支持照片、PDF、Word（.docx）、PowerPoint（.ppt、.pptx）和纯文本（.txt）"):tr("支持照片、视频、EPUB、PDF、Word、PowerPoint 和纯文本"));
  if(item.pages.reduce((n,p)=>n+(p.image?.length ?? 0),0)>previewLimit)throw Error(tr("文档图像过大，请拆分后导入"));
  if(!preview && item.kind!=='pdf')item.original=await readData(new Blob([file],{type:'application/octet-stream'}));
  return item;
}

export async function pageImage(doc:DocumentItem,index:number,signal?:AbortSignal):Promise<string>{
  const saved=doc.pages[index].image;
  if(saved)return saved;
  if(doc.kind!=='pdf' || !doc.original)throw Error(tr("缺少文档页面"));
  const {renderPdfPage}=await import('./pdf-import');
  return renderPdfPage(doc.original,index,signal);
}
