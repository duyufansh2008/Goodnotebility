import {readNotebook} from '../storage/storage';
import {request} from '../storage/personal-store';
import {tr} from '../locales/i18n';
import {powerSaving} from '../app/power';
import type {Item,Stroke} from '../ink/ink';
import type {DocumentItem} from '../documents/documents';
import {extract} from './extract';
import {SearchIndex} from './index';
import type {Model,Operation,Reply,Row,Status} from './types';

type Snapshot={revision?:string;model:Model;rows:Row[];files:Record<string,string>};
function openIndex(name:string){
  const opening=indexedDB.open(name,1);
  opening.onupgradeneeded=()=>opening.result.createObjectStore('boards');
  return request(opening);
}
// Contents stay in the local snapshot. File names and attachment bytes never enter a URL.
async function fileKey(doc:DocumentItem){
  const source=doc.original ?? JSON.stringify(doc.pages);
  const chunks=[];
  for(let i=0;i<source.length;i+=1024*1024)chunks.push(await fingerprint(source.slice(i,i+1024*1024)));
  return fingerprint(JSON.stringify([2,doc.kind,chunks,doc.rows,doc.notes]));
}
async function fingerprint(value:string){
  const bytes=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(value));
  return Array.from(new Uint8Array(bytes),v=>v.toString(16).padStart(2,'0')).join('');
}
// Compare the existing sync stamps without reading file bodies on every application launch.
// Local recovery copies do not have stamps and must always be revisited.
async function revision(db:IDBDatabase,id:number){
  const tx=db.transaction(['boards','versions']);
  const board=await request(tx.objectStore('boards').get(id));
  if(!board || board.deleted || board.recovery)return;
  const versions=tx.objectStore('versions');
  const range=IDBKeyRange.bound([board.uuid],[board.uuid,[]],false,true);
  const [keys,values]=await Promise.all([request(versions.getAllKeys(range)),request(versions.getAll(range))]);
  if(keys.length)return fingerprint(JSON.stringify([2,board.uuid,board.title,keys,values]));
}
export class Engine{
  private worker!:Worker;
  private pending=new Map<number,{ok:(rows:Row[])=>void;fail:(e:Error)=>void}>();
  private guard?:ReturnType<typeof setTimeout>;
  private accelerating=false;
  private fallback?:Promise<void>;
  private watchdog(){
    clearTimeout(this.guard);
    if(this.accelerating && this.pending.size)
      this.guard=setTimeout(()=>this.abort(),30000);
  }
  private sequence=0;
  private stopped=false;
  private pause=0;
  private index=new SearchIndex();
  private queue=new Set<number>();
  private boardNames=new Map<number,string>();
  private db?:IDBDatabase;
  private loaded=false;
  private running=false;
  private count=0;
  private visited=new Set<number>();
  private failed=new Set<number>();
  private backend='';
  private docs=new WeakMap<DocumentItem,Promise<string>>();
  private refresh=new Map<number,number>();
  private last?:{id:number;items:Map<string,Item>;snapshot:Snapshot};
  constructor(private source:IDBDatabase,private name:string,private model:Model,private update:(s:Status)=>void){}
  private report(stage:Status['stage'],note:string,progress=0){
    if(!this.stopped)this.update({enabled:true,stage,note,progress,backend:this.backend,model:this.model});
  }
  private abort=()=>{
    clearTimeout(this.guard);
    this.worker?.terminate();
    for(const p of this.pending.values())p.fail(Error('worker'));
    this.pending.clear();
  };
  private launch(gpu:boolean){
    this.accelerating=gpu;
    this.worker=new Worker(new URL('./search-ocr.ts',import.meta.url),{type:'module'});
    this.worker.onerror=()=>{
      this.abort();
      if(this.loaded && !this.accelerating){this.report('failed',tr('无法更新本机索引'));this.dispose();}
    };
    this.worker.onmessage=({data:d}:MessageEvent<Reply>)=>{
      if(d.heartbeat){this.watchdog();return;}
      const callback=this.pending.get(d.id);
      if(!callback)return;
      this.watchdog();
      if(d.progress!==undefined){
        const pct=Math.floor(d.progress*100);
        this.report(pct===100?'load':'download',pct===100?tr('正在加载识别模型'):tr('正在准备识别文件 · {0}%',pct),pct);
        return;
      }
      this.pending.delete(d.id);
      if(d.backend){
        this.backend=d.backend;
        this.accelerating=d.backend==='WebGPU';
      }
      this.watchdog();
      if(d.error)callback.fail(Error(d.error));
      else callback.ok(d.result!);
    };
    return this.call({op:'init',model:this.model,gpu});
  }
  private async call(task:Operation):Promise<Row[]>{
    if(task.op!=='init' && this.fallback)await this.fallback;
    const gpu=this.accelerating;
    try{
      if(task.op==='scan' && gpu)return await this.post({op:'scan',image:await createImageBitmap(task.image)});
      return await this.post(task);
    }
    catch(error){
      if(task.op==='init' || this.stopped || !gpu)throw error;
      // A device can disappear after the warm-up. Retry with a new CPU-only runtime.
      this.fallback??=(async()=>{
        this.abort();
        await this.launch(false);
      })();
      await this.fallback;
      return this.post(task);
    }
  }
  private post(task:Operation){
    return new Promise<Row[]>((ok,fail)=>{
      if(this.stopped)throw Error('cancelled');
      const id=++this.sequence;
      this.pending.set(id,{ok,fail});
      this.watchdog();
      this.worker.postMessage({id,task},task.op==='scan'?[task.image]:[]);
    });
  }
  private active=(e:Event)=>{
    if(e instanceof PointerEvent && e.type==='pointermove' && !e.buttons)return;
    if(this.pause-Date.now()>(powerSaving?3850:1350))return;
    this.pause=Date.now()+(powerSaving?4000:1500);
    this.worker?.postMessage({pause:this.pause});
  };
  private idle=async()=>{
    do{
      if(this.stopped)throw Error('cancelled');
      await new Promise(resolve=>setTimeout(resolve,Math.min(500,Math.max(12,this.pause-Date.now()))));
    }while(this.pause>Date.now() || document.hidden);
    if(this.stopped)throw Error('cancelled');
  };
  async start(){
    try{
      this.db=await openIndex(this.name);
      if(this.stopped){this.db.close();return;}
      this.db.onversionchange=()=>{this.dispose();this.update({enabled:true,model:this.model,stage:'failed',note:tr('请刷新页面以重新加载索引'),progress:0});};
      const store=this.db.transaction('boards','readwrite').objectStore('boards');
      for(const id of await request(store.getAllKeys()))if(!this.boardNames.has(Number(id)))store.delete(id);
      try{await this.launch(!powerSaving && 'gpu' in navigator);}
      catch(err){
        if(this.stopped || powerSaving || !('gpu' in navigator))throw err;
        this.abort();await this.launch(false);
      }
      if(this.stopped)return;
      this.loaded=true;
      for(const event of ['pointerdown','pointermove','keydown'])window.addEventListener(event,this.active,true);
      void this.run();
    }catch{
      this.abort();
      this.report('failed',tr('无法准备识别文件，请检查网络和本机空间后重试'));
    }
  }
  dispose(){
    this.stopped=true;this.abort();this.db?.close();
    for(const event of ['pointerdown','pointermove','keydown'])window.removeEventListener(event,this.active,true);
  }
  async recognize(strokes:Stroke[]){
    if(!this.loaded || this.stopped)throw Error(tr('正在加载识别模型'));
    return (await this.call({op:'ink',strokes,previous:[]})).map(r=>r.text).filter(Boolean).join('\n');
  }
  find(q:string){return this.index.find(q).filter(hit=>!this.queue.has(hit.board));}
  boards(names:Map<number,string>){
    for(const id of this.boardNames.keys())if(!names.has(id)){
      this.index.remove(id);this.visited.delete(id);this.queue.delete(id);this.failed.delete(id);this.refresh.delete(id);
      if(this.last?.id===id)this.last=undefined;
      this.db?.transaction('boards','readwrite').objectStore('boards').delete(id);
    }
    const before=this.boardNames;this.boardNames=names;
    for(const [id,name] of names)if(before.get(id)!==name)this.change(id);
  }
  change(id:number,batch?:[string,Item|null][]){
    if(!this.boardNames.has(id) || this.stopped)return;
    if(this.last?.id===id){
      if(batch)for(const [key,item] of batch){if(item)this.last.items.set(key,item);else this.last.items.delete(key);}
      else this.last=undefined;
    }
    this.refresh.set(id,(this.refresh.get(id)??0)+1);
    this.queue.add(id);
    if(batch)this.pause=Date.now()+(powerSaving?4000:1500);
    if(this.loaded)void this.run();
  }
  private async run(){
    if(this.running)return;
    this.running=true;
    try{
      while(this.queue.size){
        const id=this.queue.values().next().value!;
        const version=this.refresh.get(id);
        const current=()=>!this.stopped && this.refresh.get(id)===version;
        this.report('index',tr('正在建立索引 · {0}/{1}',this.count,this.count+this.queue.size),Math.floor(100*this.count/(this.count+this.queue.size)));
        await this.idle();
        if(!current())continue;
        let partial=false;
        try{
          const last=this.last?.id===id?this.last:undefined;
          const old:Snapshot|undefined=last?.snapshot??await request(this.db!.transaction('boards').objectStore('boards').get(id));
          const previous=old?.model===this.model?old:undefined;
          const stamp=await revision(this.source,id);
          if(!current())continue;
          if(!this.visited.has(id) && stamp && previous?.revision===stamp){
            this.index.replace(id,previous.rows);
            this.visited.add(id);this.queue.delete(id);this.count++;continue;
          }
          const items=last?.items??new Map((await readNotebook(this.source,id)).map(item=>[item.id,item]));
          if(!current())continue;
          const snapshot:Snapshot={model:this.model,files:Object.create(null),rows:[{kind:'title',text:this.boardNames.get(id)!}]};
          const strokes:Stroke[]=[],docs:DocumentItem[]=[];
          for(const item of items.values()){
            if(item.tool==='document'){docs.push(item);snapshot.rows.push({kind:'file',id:item.id,text:item.name});}
            else if(item.tool==='text')snapshot.rows.push({kind:'text',id:item.id,text:item.text});
            else if(!item.book || items.has(item.book.id))strokes.push(item);
          }
          if(strokes.length){
            const ink=await this.call({op:'ink',strokes,previous:previous?.rows.filter(r=>r.kind==='ink')??[]});
            snapshot.rows.push(...ink);
          }
          for(const doc of docs){
            await this.idle();
            if(!current())break;
            try{
              if(doc.kind==='video' || doc.kind==='recording')continue;
              if(!this.docs.has(doc))this.docs.set(doc,fileKey(doc));
              const key=await this.docs.get(doc)!;
              if(previous?.files[doc.id]===key){
                for(const row of previous.rows)if(row.kind==='page' && row.id===doc.id)snapshot.rows.push(row);
              }else{
                const pages=await extract(doc,image=>this.call({op:'scan',image}),async()=>{
                  await this.idle();if(!current())throw Error('updated');
                });
                for(const row of pages)snapshot.rows.push(row);
              }
              snapshot.files[doc.id]=key;
            }catch{partial=true;}
          }
          if(!current())continue;
          if(!partial)snapshot.revision=stamp;
          this.visited.add(id);
          this.index.replace(id,snapshot.rows);
          this.last={id,items,snapshot};
          const tx=this.db!.transaction('boards','readwrite');
          await new Promise<void>((resolve,reject)=>{
            tx.oncomplete=()=>resolve();tx.onabort=()=>reject(tx.error);
            tx.objectStore('boards').put(snapshot,id);
          });
        }catch{partial=true;this.index.remove(id);}
        if(!current())continue;
        if(partial)this.failed.add(id);else this.failed.delete(id);
        this.queue.delete(id);this.count++;
      }
      this.report('ready',this.failed.size?tr('有 {0} 块画板未完整索引，可在设置中重建',this.failed.size):tr('本机索引已更新'),100);
    }catch{this.report('failed',tr('无法更新本机索引'));}
    finally{this.running=false;this.count=0;}
  }
}
