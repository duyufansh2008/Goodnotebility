import {officeExpandedLimit,type DocumentItem} from '../documents/documents';
import {fileBytes,pageImage,imageOf} from '../documents/local-media';
import type {Row} from './types';

async function office(doc:DocumentItem){
  const {default:JSZip}=await import('jszip');
  const zip=await JSZip.loadAsync(fileBytes(doc.original!));
  let total=0;
  for(const entry of Object.values(zip.files)){
    total+=(entry as unknown as {_data?:{uncompressedSize:number}})._data?.uncompressedSize ?? 0;
    if(total>officeExpandedLimit)throw Error('Office expansion limit');
  }
  const word=doc.kind==='word';
  const paths:string[]=[];
  if(word)paths.push('word/document.xml');
  else{
    const read=async(path:string)=>new DOMParser().parseFromString(await zip.file(path)!.async('string'),'application/xml');
    const manifest=await read('ppt/presentation.xml');
    const links=await read('ppt/_rels/presentation.xml.rels');
    const slides=new Map<string,string>();
    for(const link of links.getElementsByTagNameNS('*','Relationship')){
      const id=link.getAttribute('Id'),target=link.getAttribute('Target');
      if(!id || !target || link.getAttribute('TargetMode')==='External')continue;
      const path=new URL(target,'https://package.invalid/ppt/presentation.xml').pathname.slice(1);
      if(/^ppt\/slides\/[^/]+\.xml$/.test(path))slides.set(id,path);
    }
    const list=manifest.getElementsByTagNameNS('*','sldIdLst')[0];
    for(const slide of list.children){
      if(slide.localName!=='sldId')continue;
      const id=Array.from(slide.attributes).find(a=>a.localName==='id' && a.namespaceURI)?.value;
      const path=id && slides.get(id);
      if(!path || !zip.file(path))return [];
      paths.push(path);
    }
    if(paths.length!==doc.pages.length)return [];
  }
  const texts:string[]=[];
  for(const path of paths){
    const file=zip.file(path);
    if(!file)continue;
    const xml=new DOMParser().parseFromString(await file.async('string'),'application/xml');
    const parts=[''];
    for(const tag of xml.getElementsByTagName('*')){
      if(tag.localName==='t')parts[parts.length-1]+=tag.textContent;
      if(tag.localName==='p')parts[parts.length-1]+='\n';
      if(word && (tag.localName==='lastRenderedPageBreak'||tag.localName==='br' && tag.getAttribute('w:type')==='page'))parts.push('');
    }
    texts.push(...parts);
  }
  return texts;
}

export async function extract(doc:DocumentItem,scan:(image:ImageBitmap)=>Promise<Row[]>,idle:()=>Promise<void>){
  const rows:Row[]=[];
  const add=(page:number,text:string)=>{
    if(text.trim())rows.push({kind:'page',id:doc.id,page,text:text.trim()});
  };
  for(const n of doc.notes??[])add(n.page,n.text);
  if(doc.kind==='video')return rows;
  if(doc.rows){for(const row of doc.rows)add(1,row.join(' '));return rows;}
  if(doc.kind==='epub' && doc.original){
    const {openBook}=await import('../documents/epub');
    const book=await openBook(fileBytes(doc.original));
    book.pages.forEach((p,i)=>add(i+1,p.text));
    return rows;
  }
  if(doc.kind==='text' && doc.original && doc.pages.length===1){
    add(1,new TextDecoder().decode(fileBytes(doc.original)));
    if(doc.pages.length===1)return rows;
  }
  if((doc.kind==='word'||doc.kind==='presentation') && doc.original){
    const texts=await office(doc).catch(()=>[]);
    if(texts.length===doc.pages.length && texts.every(t=>t.trim())){
      texts.forEach((s,i)=>add(i+1,s));
      return rows;
    }
    // Word pagination depends on fonts. Keep the source searchable, then locate rendered lines.
    if(texts.length)rows.push({kind:'page',id:doc.id,text:texts.join('\n')});
  }
  const pdf=doc.kind==='pdf' && doc.original?(await import('../documents/pdf-import')).openPdf(fileBytes(doc.original)):undefined;
  try{
    const document=await pdf?.promise;
    for(let page=1;page<=doc.pages.length;page++){
      await idle();
      if(document){
        const p=await document.getPage(page);
        try{
          const content=await p.getTextContent();
          const view=p.getViewport({scale:1});
          let text='',region:Row['region'];
          const start=rows.length;
          function flush(){
            if(text.trim())rows.push({kind:'page',id:doc.id,page,text:text.trim(),region});
            text='';region=undefined;
          }
          for(const item of content.items){
            if(!('str' in item))continue;
            text+=item.str;
            const [, , , ,x,y]=item.transform;
            const [x1,y1,x2,y2]=view.convertToViewportRectangle([x,y,x+item.width,y+item.height]);
            if(item.width && item.height)region={
              x:Math.min(region?.x??1,x1/view.width,x2/view.width),
              y:Math.min(region?.y??1,y1/view.height,y2/view.height),
              right:Math.max(region?.right??0,x1/view.width,x2/view.width),
              bottom:Math.max(region?.bottom??0,y1/view.height,y2/view.height)
            };
            if(item.hasEOL)flush();
          }
          flush();
          if(rows.length>start)continue;
        }finally{p.cleanup();}
      }
      const image=await imageOf(await pageImage(doc,page-1));
      await idle();
      const bitmap=await createImageBitmap(image);
      try{
        const found=await scan(bitmap);
        for(const row of found)rows.push({...row,id:doc.id,page});
      }finally{bitmap.close();}
    }
    return rows;
  }finally{await pdf?.destroy();}
}
