import {tr} from '../locales/i18n';
import {overlap,type Box} from '../ink/ink';
import {fileBytes,pageImage} from '../documents/local-media';
import {visibleFrames,pageFrames,validDocument,type DocumentItem} from '../documents/documents';
import {pageInkLayer} from '../documents/export-documents';
import {spreadFrame} from '../documents/book-spread';
import {blockCenter,editableBlock,moveBlock,resizeBlock,rotateBlock} from '../canvas/blocks';
import {isSheet,updatedSheet} from '../text/sheet';
import {previewImage} from './assistant-media';
import {catalogSize,readLimit,type BoardInput,type BoardEntry,type Edit,type Inspect} from '../../shared/assistant-board-tools';
import type {TextItem} from '../text/text';
import type {Scene} from '../canvas/scene';
import type {Source} from './assistant-history';

export type Target=DocumentItem|TextItem;
export type BoardView={
  scene:Scene;view:Box;turns:Map<string,number>;reading:string;page?:number;selected?:string;
  current:()=>boolean;
};
export type PendingEdit={before:Target;after:Target;summary:string};
type Entry={target:Target;info:BoardEntry};
const changed=()=>Error(tr('画板内容已变化，请重新提问'));
const invalid=()=>Error(tr('无法按此要求修改，请指定文件和改动'));
const unavailable=()=>Error(tr('没有找到对应的画板资料或页码'));

function catalog({scene,view,turns,reading,page,selected}:BoardView,question:string){
  const entries:Entry[]=[];
  for(const target of scene.documents.values()){
    if(target.kind==='recording')continue;
    const open=reading===target.id;
    const frames=visibleFrames(target,turns.get(target.id));
    const hit=frames.find(f=>overlap(open?spreadFrame(target).box:f.box,view));
    entries.push({target,info:{ref:0,name:target.name,kind:target.kind,
      selected:selected===target.id,visible:!!hit,
      pages:target.kind==='epub' || target.kind==='video'?undefined:target.pages.length,
      page:open?page:hit?hit.index+1:target.pdfMode==='flip'?(turns.get(target.id)??0)+1:undefined}});
  }
  for(const {stroke,box} of scene.entries.values()){
    if(stroke.tool!=='text')continue;
    entries.push({target:stroke,info:{ref:0,name:stroke.text.trim().slice(0,42),kind:'text_block',
      selected:selected===stroke.id,visible:overlap(box,view)}});
  }
  // On large boards, bring named objects into the first batch even if they are far away.
  const q=question.toLowerCase();
  const rank=({info}:Entry)=>{
    const name=info.name.toLowerCase().replace(/\.[a-z0-9]{2,5}$/,'');
    return Number(info.selected)*8+Number(!!name && q.includes(name))*4+
      Number(info.kind!=='text_block')*2+Number(info.visible);
  };
  entries.reverse();
  if(entries.length>catalogSize)entries.sort((a,b)=>rank(b)-rank(a));
  entries.forEach((e,i)=>e.info.ref=i+1);
  return entries;
}

async function details(scene:Scene,item:Target,page:number,signal:AbortSignal){
  const index=page-1;
  if(item.tool==='text'){
    if(index)throw unavailable();
    return {text:item.text};
  }
  if(item.kind==='epub' && item.original){
    const {openBook}=await import('../documents/epub');
    const book=await openBook(fileBytes(item.original));
    const leaf=book.pages[index];
    if(!leaf)throw unavailable();
    const picture=leaf.image && await book.picture(leaf.image);
    return {text:JSON.stringify({pages:book.pages.length,body:leaf.text,note:item.notes?.find(n=>n.page===page)?.text}),
      image:picture?await previewImage(picture):undefined};
  }
  if(item.kind==='video' && item.original && index){
    const {videoPage}=await import('../documents/video');
    const file=new File([fileBytes(item.original)],item.name,{type:item.videoType});
    const frame=await videoPage(file,index,signal);
    return {image:frame.page.image,text:JSON.stringify({seconds:index})};
  }
  if(!item.pages[index])throw unavailable();
  if(isSheet(item)){
    const text=JSON.stringify(item.rows);
    if(text.length<=32000)return {text};
  }
  let overlay:HTMLCanvasElement|undefined;
  if(item.kind==='pdf'){
    const marks=[...scene.bookInk.values()].filter(s=>s.book?.id===item.id && s.book.page===page);
    overlay=pageInkLayer(scene,item,pageFrames(item)[index],marks);
  }
  return {image:await previewImage(await pageImage(item,index,signal),overlay)};
}

// A tool can only refer to objects captured for this question, on the current board.
// The browser resolves the reference. Neither local IDs nor original files leave it.
export function boardSession(view:BoardView,question:string,attachmentPages=0){
  if(!Number.isInteger(attachmentPages) || attachmentPages<0 || attachmentPages>=readLimit)return;
  const entries=catalog(view,question);
  if(!entries.length)return;
  const input:BoardInput={items:entries.slice(0,catalogSize).map(e=>e.info),total:entries.length,reads:[]};
  const sources:Source[]=[];
  function check(){
    if(!view.current())throw changed();
    for(const {ref} of input.reads){
      const {target}=entries[ref-1];
      if(view.scene.get(target.id)!==target)throw changed();
    }
  }
  function get(ref:number){
    check();
    const entry=entries[ref-1];
    if(!entry || ref>input.items.length)throw unavailable();
    if(view.scene.get(entry.target.id)!==entry.target)throw changed();
    return entry;
  }
  return {
    input,sources,check,
    async inspect({ref,page}:Inspect,signal:AbortSignal){
      if(input.reads.length+attachmentPages>=readLimit || input.reads.some(r=>r.ref===ref && r.page===page))throw unavailable();
      const {target,info}=get(ref);
      const detail=await details(view.scene,target,page,signal);
      signal.throwIfAborted();check();
      input.reads.push({ref,page,...detail});
      const suffix=info.kind==='video'?' · '+(page-1)+' s':info.kind==='epub' || (info.pages??0)>1?' · '+tr('第 {0} 页',page):'';
      sources.push({id:target.id,page,label:info.name+suffix});
    },
    edit({ref,change}:Edit):PendingEdit{
      const {target:before,info}=get(ref);
      if(!input.reads.some(r=>r.ref===ref))throw invalid();
      let after:Target,summary:string;
      if(change.action==='rewrite' && before.tool==='text'){
        after={...before,text:change.text};delete after.milesExercise;summary=change.text;
      }else if(change.action==='rename' && before.tool==='document'){
        after={...before,name:change.name.trim()};summary=before.name+' → '+after.name;
      }else if(change.action==='cells' && isSheet(before)){
        const rows=before.rows.map(row=>row.slice());
        const columns=Math.max(...rows.map(row=>row.length));
        const edits=change.cells.map(({row,column,value})=>{
          const line=rows[row-1];
          if(!line || column<1 || column>columns)throw invalid();
          while(line.length<column)line.push('');
          const label=String.fromCharCode(64+column)+row+'  '+JSON.stringify(line[column-1])+' → '+JSON.stringify(value);
          line[column-1]=value;
          return label;
        });
        after=updatedSheet(before,rows);summary=edits.join('\n');
      }else if(change.action==='transform' && editableBlock(before)){
        const page=before.id===view.reading?0:view.turns.get(before.id);
        const center=blockCenter(before,page);
        const next=resizeBlock(before,change.scale);
        const to=blockCenter(next,page);
        after=rotateBlock(moveBlock(next,center.x-to.x,center.y-to.y),(before.rotation??0)+change.degrees*Math.PI/180,page);
        summary=info.name+' · ×'+change.scale+' · '+change.degrees+'°';
      }else throw invalid();
      if(after.tool==='document' && !validDocument(after))throw invalid();
      return {before,after,summary};
    }
  };
}
