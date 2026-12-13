import {tr} from '../locales/i18n.ts';
import {documentAccept} from './documents';

const pdfType='application/pdf';
const hasPdfType=(type:string)=>/^(?:web )?(?:application\/(?:x-)?pdf|com\.adobe\.pdf)$/i.test(type);
const accepted=[...documentAccept.split(','),'.mileswrite','.json'];
const documentTypes=[
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'application/vnd.openxmlformats-officedocument.presentationml.presentation','application/vnd.ms-powerpoint','text/plain'
];

function pdfFile(file:File) {
  if(/\.pdf$/i.test(file.name) && file.type===pdfType)return file;
  const name=file.name.trim() || tr("粘贴的文档");
  return new File([file],/\.pdf$/i.test(name)?name:name+'.pdf',{type:pdfType});
}

function supported(file:File){
  const ext='.'+file.name.split('.').at(-1)?.toLowerCase();
  return accepted.includes(ext) || accepted.includes(file.type) || documentTypes.includes(file.type);
}

export function clipboardLink(data:DataTransfer):URL|undefined {
  const uri=data.getData('text/uri-list').split(/\r?\n/).find(line=>line && !line.startsWith('#')) || data.getData('text/plain').trim();
  try{return uri?new URL(uri):undefined;}catch{return undefined;}
}

function fileName(url:URL|undefined){
  try{return decodeURIComponent(url?.pathname.split('/').at(-1) ?? '').toLowerCase();}
  catch{return '';}
}

/** Capture file handles during the paste event, before the data store becomes protected. */
export function transferFile(data:DataTransfer,link:URL|undefined):Promise<File|undefined>|undefined {
  const handles=[...data.files].map(file=>({file,type:file.type}));
  for(const item of data.items ?? []){
    if(item.kind!=='file')continue;
    const file=item.getAsFile();
    if(file)handles.push({file,type:item.type});
  }
  const files=handles.filter(({file})=>file.size>0);
  if(!files.length)return;
  const linkedName=fileName(link);
  return (async()=>{
    const pdfs=files.filter(({file,type})=>hasPdfType(type) || hasPdfType(file.type) || /\.pdf$/i.test(file.name));
    const linked=pdfs.findIndex(({file})=>file.name.toLowerCase()===linkedName);
    if(linked>0)pdfs.unshift(...pdfs.splice(linked,1));
    const unknown=files.filter(({file})=>!file.type || file.type==='application/octet-stream');
    for(const {file} of [...pdfs,...unknown]){
      if(await isPdf(file))return pdfFile(file);
    }
    const documents=files.filter(({file,type})=>!hasPdfType(type) && !hasPdfType(file.type) && !/\.pdf$/i.test(file.name) && supported(file));
    return (documents.find(({file})=>file.name.toLowerCase()===linkedName) ?? documents[0])?.file;
  })();
}

async function isPdf(blob:Blob){
  try{return (await blob.slice(0,1024).text()).includes('%PDF-');}
  catch{return false;}
}

export function canReadClipboardPdf(){
  return typeof navigator.clipboard?.read==='function' && typeof globalThis.ClipboardItem?.supports==='function' &&
    (ClipboardItem.supports(pdfType) || ClipboardItem.supports('web '+pdfType));
}

export async function readClipboardPdf(link:URL|undefined){
  for(const item of await navigator.clipboard.read()){
    const type=item.types.find(hasPdfType);
    if(!type)continue;
    const blob=await item.getType(type);
    if(await isPdf(blob))return pdfFile(new File([blob],fileName(link),{type:pdfType}));
  }
}
