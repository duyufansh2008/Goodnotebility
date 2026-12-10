const pdfType='application/pdf';
const hasPdfType=(type:string)=>/^(?:web )?(?:application\/(?:x-)?pdf|com\.adobe\.pdf)$/i.test(type);

function pdfFile(blob:Blob) {
  const name=blob instanceof File && blob.name.trim() ? blob.name : '粘贴的文档';
  if(blob instanceof File && /\.pdf$/i.test(name))return blob;
  return new File([blob],name+'.pdf',{type:pdfType});
}

/** Capture file handles during the paste event, before the data store becomes protected. */
export function transferPdf(data:DataTransfer):Promise<File|null>|null {
  const files=[...data.files];
  for(const item of data.items ?? []){
    if(item.kind!=='file')continue;
    const file=item.getAsFile();
    if(file && hasPdfType(item.type))return Promise.resolve(pdfFile(file));
    if(file && !files.includes(file))files.push(file);
  }
  const pdf=files.find(f=>hasPdfType(f.type) || /\.pdf$/i.test(f.name));
  if(pdf)return Promise.resolve(pdfFile(pdf));
  const unknown=files.filter(f=>!f.type || f.type==='application/octet-stream');
  if(!unknown.length)return null;
  return (async()=>{
    for(const f of unknown){
      if((await f.slice(0,1024).text()).includes('%PDF-'))return pdfFile(f);
    }
    return null;
  })();
}

export async function readClipboardPdf() {
  for(const item of await navigator.clipboard.read()){
    const type=item.types.find(hasPdfType);
    if(type)return pdfFile(await item.getType(type));
  }
  return null;
}
