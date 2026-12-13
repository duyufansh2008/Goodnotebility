import JSZip from 'jszip';
import {bitmap,imageOf,readData} from './local-media';
import {officeExpandedLimit,type DocumentPage} from './documents';
import {tr} from '../locales/i18n';

const invalid=()=>Error(tr('无法读取 EPUB，请选择未加密的完整书籍'));
const oversized=()=>Error(tr('EPUB 解压后过大，请拆分书籍'));
const elements=(root:Document,name:string)=>[...root.getElementsByTagNameNS('*',name)];
const attr=(node:Element|undefined,name:string)=>node?.getAttribute(name) || '';
function resolve(base:string,path:string){
  if(!path || /^(?:[\w+.-]+:|\/\/)/i.test(path))return '';
  const url=new URL(path,new URL(base,'https://book.invalid/'));
  return url.origin==='https://book.invalid'?decodeURIComponent(url.pathname.slice(1)):'';
}

export type BookPage={text:string;image?:string};
export async function openBook(source:File|Uint8Array,coverOnly=false){
  const zip=await JSZip.loadAsync(source).catch(()=>{throw invalid();});
  const entries=Object.values(zip.files);
  if(entries.length>20000)throw oversized();
  let expanded=0;
  for(const entry of entries){
    expanded+=(entry as unknown as {_data?:{uncompressedSize:number}})._data?.uncompressedSize??0;
    if(expanded>officeExpandedLimit)throw oversized();
  }
  async function read(path:string,max:number){
    const entry=zip.file(path);
    if(!entry)throw invalid();
    const size=(entry as unknown as {_data:{uncompressedSize:number}})._data.uncompressedSize;
    if(size>max)throw oversized();
    const chunks:Uint8Array[]=[];
    let total=0;
    const stream=(entry as typeof entry & {internalStream(type:'uint8array'):JSZip.JSZipStreamHelper<Uint8Array>}).internalStream('uint8array');
    await new Promise<void>((done,fail)=>{
      stream.on('data',chunk=>{
        total+=chunk.length;
        if(total>max || total>size){stream.pause();fail(oversized());return;}
        chunks.push(chunk);
      }).on('end',()=>done()).on('error',fail).resume();
    });
    if(total!==size)throw invalid();
    const bytes=new Uint8Array(total);
    let offset=0;
    for(const chunk of chunks){bytes.set(chunk,offset);offset+=chunk.length;}
    return bytes;
  }
  async function xml(path:string){
    const bytes=await read(path,8*1024*1024);
    const utf16=bytes[0]===255 && bytes[1]===254?'utf-16le':bytes[0]===254 && bytes[1]===255?'utf-16be':'utf-8';
    const body=new TextDecoder(utf16).decode(bytes);
    // Never attach book markup to the live document. Ignore scripts, styles and remote resources.
    if(/<!ENTITY/i.test(body))throw invalid();
    const decoder=document.createElement('textarea');
    const markup=body.replace(/<!DOCTYPE[^>]*>/i,'').replace(/&([a-zA-Z][a-zA-Z0-9]+);/g,(match,name)=>{
      if(['amp','lt','gt','quot','apos'].includes(name))return match;
      // Only one named entity can reach the decoder, never markup from the book.
      decoder.innerHTML=match;
      return Array.from(decoder.value,ch=>'&#'+ch.codePointAt(0)+';').join('');
    });
    const doc=new DOMParser().parseFromString(markup,'application/xml');
    if(elements(doc,'parsererror').length)throw invalid();
    return doc;
  }
  async function picture(path:string){
    if(!path || !zip.file(path))return;
    const data=await read(path,16*1024*1024);
    const type=data[0]===255 && data[1]===216?'jpeg':data[0]===137 && data[1]===80?'png':
      data[0]===71 && data[1]===73?'gif':data[0]===82 && data[8]===87?'webp':'';
    if(type)return readData(new Blob([new Uint8Array(data)],{type:'image/'+type}));
  }
  const container=await xml('META-INF/container.xml');
  const path=attr(elements(container,'rootfile')[0],'full-path');
  const opf=await xml(path);
  const title=elements(opf,'title')[0]?.textContent?.trim() || '';
  const files=elements(opf,'item');
  const manifest=new Map(files.map(item=>[item.id,resolve(path,attr(item,'href'))]));
  const coverId=attr(elements(opf,'meta').find(e=>attr(e,'name')==='cover'),'content');
  let cover=manifest.get(coverId) || manifest.get(files.find(e=>attr(e,'properties').split(/\s+/).includes('cover-image'))?.id??'');
  const guide=elements(opf,'reference').find(e=>attr(e,'type')==='cover');
  if(!cover && guide){
    const href=resolve(path,attr(guide,'href'));
    if(/\.(png|jpe?g|webp|gif)$/i.test(href))cover=href;
    else if(href && zip.file(href)){
      const page=await xml(href);
      const img=elements(page,'img')[0] || elements(page,'image')[0];
      cover=resolve(href,attr(img,'src') || attr(img,'href') || attr(img,'xlink:href'));
    }
  }
  const spine=[...new Set(elements(opf,'itemref').map(ref=>manifest.get(attr(ref,'idref'))).filter(Boolean))];
  if(!spine.length)throw invalid();
  const pages:BookPage[]=[];
  let textSize=0;
  function append(text:string){
    const value=text.replace(/[ \t\r]+/g,' ').replace(/ *\n\s*/g,'\n').trim();
    if(!value)return;
    textSize+=value.length;
    if(textSize>12000000)throw oversized();
    // Stable page breaks keep notes attached across different displays.
    for(let start=0;start<value.length;){
      let end=Math.min(start+750,value.length);
      if(end<value.length){
        const stop=Math.max(value.lastIndexOf('\n',end),value.lastIndexOf(' ',end),value.lastIndexOf('。',end));
        if(stop>start+480)end=stop+1;
        if(/[\uD800-\uDBFF]/.test(value[end-1]))end--;
      }
      pages.push({text:value.slice(start,end)});start=end;
    }
  }
  for(const chapter of spine){
    if(!chapter)continue;
    if(/\.(png|jpe?g|webp|gif)$/i.test(chapter)){
      if(!cover && !pages.length)cover=chapter;
      else if(chapter!==cover)pages.push({text:'',image:chapter});
      continue;
    }
    const doc=await xml(chapter);
    const body=elements(doc,'body')[0] || doc.documentElement;
    let text='';
    const visit=(node:Node,depth:number)=>{
      if(depth>128)throw invalid();
      if(node.nodeType===Node.TEXT_NODE || node.nodeType===Node.CDATA_SECTION_NODE){text+=node.textContent;return;}
      if(!(node instanceof Element))return;
      const tag=node.localName.toLowerCase();
      if(['script','style','head','iframe','object','audio','video','noscript'].includes(tag))return;
      if(tag==='img' || tag==='image'){
        const image=resolve(chapter,attr(node,'src') || attr(node,'href') || attr(node,'xlink:href'));
        if(image && zip.file(image)){
          if(!cover && !pages.length && !text.trim())cover=image;
          append(text);text='';
          if(image!==cover || pages.length)pages.push({text:attr(node,'alt'),image});
        }
        return;
      }
      const block=/^(p|h[1-6]|br|li|div|section|tr|blockquote)$/.test(tag);
      if(block)text+='\n';
      for(const child of node.childNodes)visit(child,depth+1);
      if(block)text+='\n';
    };
    visit(body,0);append(text);
    if(pages.length>=100000)throw oversized();
    if(coverOnly && pages.length)break;
  }
  if(!pages.length && !cover)throw invalid();
  return {pages,picture,cover,title};
}

export async function bookCover(file:File):Promise<DocumentPage>{
  const {title,cover,picture}=await openBook(file,true);
  const data=cover && await picture(cover);
  const img=data?await imageOf(data).catch(()=>null):null;
  const ratio=img?img.naturalWidth/img.naturalHeight:.7;
  const height=Math.min(480,380/ratio),width=height*ratio;
  const canvas=bitmap(width,height,2),c=canvas.getContext('2d')!;
  if(img)c.drawImage(img,0,0,canvas.width,canvas.height);
  else{
    c.scale(2,2);c.fillStyle='#23465b';c.fillRect(0,0,width,height);
    c.fillStyle='#e2cda0';c.fillRect(20,0,2,height);c.fillRect(44,72,33,2);
    c.font='600 24px serif';c.fillStyle='#fff8e9';
    const name=title || file.name.replace(/\.epub$/i,'');
    let line='',y=120;
    for(const ch of name){
      if(c.measureText(line+ch).width>width-82){c.fillText(line,44,y);line='';y+=36;if(y>height-92)break;}
      line+=ch;
    }
    c.fillText(line,44,y);
    c.font='14px sans-serif';c.fillText('EPUB',44,height-42);
  }
  return {width,height,image:canvas.toDataURL('image/jpeg',.9)};
}
