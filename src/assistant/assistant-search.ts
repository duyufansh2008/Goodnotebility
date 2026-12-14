import {fileBytes} from '../documents/local-media';
import type {DocumentItem} from '../documents/documents';
import {clock} from '../voice/recording';
import {unavailable,withPdf} from './assistant-pages';

type Book=Awaited<ReturnType<typeof import('../documents/epub').openBook>>;
export type Lookup={segments?:number[];book?:Book};

export async function bookFor(entry:Lookup,item:DocumentItem){
  if(!entry.book){
    const {openBook}=await import('../documents/epub');
    entry.book=await openBook(fileBytes(item.original!));
  }
  return entry.book;
}

export const fold=(text:string)=>text.normalize('NFKC').toLowerCase().replace(/\s+/g,'');

// Keep only page numbers, timestamps and ranking scores. No OCR models,
// global search indexes, original audio or matching body text are sent.
export async function locatePages(entry:Lookup,item:DocumentItem,query:string,signal:AbortSignal){
  const phrase=fold(query);
  if(!phrase)throw unavailable();
  const terms=[...new Set(query.split(/[^\p{L}\p{N}]+/u).map(fold).filter(s=>s.length>1 && s!==phrase))];
  const hits=new Map<number,{score:number;time?:number}>();
  let incomplete=false;
  function consider(page:number,text:string,time?:number){
    const value=fold(text);
    if(!value){incomplete=true;return;}
    const score=Number(value.includes(phrase))*100+terms.filter(term=>value.includes(term)).length;
    if(score>(hits.get(page)?.score??0))hits.set(page,{score,time});
  }
  signal.throwIfAborted();
  if(item.kind==='pdf' && item.original){
    await withPdf(fileBytes(item.original),signal,async pdf=>{
      for(let i=1;i<=pdf.numPages;i++){
        signal.throwIfAborted();
        const page=await pdf.getPage(i);
        try{
          const content=await page.getTextContent();
          consider(i,content.items.map(part=>'str' in part?part.str:'').join(' '));
        }finally{page.cleanup();}
      }
    });
  }else if(item.kind==='recording' && item.voice && entry.segments){
    for(const [i,offset] of entry.segments.entries()){
      const rows=item.voice.rows.slice(offset,entry.segments[i+1]);
      consider(i+1,rows.map(r=>r.text).join(' '),rows[0].time);
    }
  }else if(item.kind==='epub' && item.original){
    const book=await bookFor(entry,item);
    book.pages.forEach((leaf,i)=>consider(i+1,leaf.text));
    for(const note of item.notes??[])if(note.page>0)consider(note.page,note.text);
  }else if((item.kind==='word' || item.kind==='presentation') && item.original){
    const {extract}=await import('../search/extract');
    // If the Office text cannot be mapped to rendered pages, stop before
    // extract's image scan fallback. Ask for a page number instead.
    const noLayout=Symbol();
    try{
      const rows=await extract(item,async()=>[],async()=>{throw noLayout;});
      for(const row of rows)if(row.page)consider(row.page,row.text);
    }catch(error){if(error!==noLayout)throw error;incomplete=true;}
  }else throw unavailable();
  signal.throwIfAborted();
  if(!hits.size)return incomplete?'No matches in searchable text. Some pages have no text layer. Ask for a page number.':'No matches in searchable text.';
  const ranked=[...hits].sort(([a,x],[b,y])=>y.score-x.score || a-b);
  let result='';
  for(const [page,{time,score}] of ranked){
    if(score<ranked[0][1].score)break;
    const hint='page='+page+(time===undefined?'':' @'+clock(time));
    if(result.length+hint.length>396)return result+' …';
    result+=(result?' | ':'')+hint;
  }
  return result;
}
