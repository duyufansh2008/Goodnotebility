import JSZip from 'jszip';
import {officeExpandedLimit} from './documents';

export async function openZip(source:File|Uint8Array,invalid:()=>Error,oversized:()=>Error){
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
  return {zip,read};
}
