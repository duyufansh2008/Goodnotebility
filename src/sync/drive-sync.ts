import {tr} from '../locales/i18n';
import {api,activeSubject} from '../app/access';
import {applyPack,hasSeen,pendingPack,readMeta,writeMeta,InvalidPack,type Pack} from '../storage/personal-store';

const google='https://www.googleapis.com',base=google+'/drive/v3';
const prefix='miles-write-v1-',indexPrefix='miles-write-index-v1-';
type Entry={id:string;data:string};
const chunkSize=32,small=96*1024;
async function checksum(text:string){
  const hash=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(text));
  return Array.from(new Uint8Array(hash),byte=>byte.toString(16).padStart(2,'0')).join('');
}
type Grant={token:string;subject:string;expires:number};
type FileInfo={id:string;name:string;size?:string;trashed?:boolean;sha256Checksum?:string};

// Files are immutable batches. A retry can repeat a batch without repeating an edit.
export class DriveSync{
  private grant?:Grant;
  private timer?:ReturnType<typeof setTimeout>;
  private periodic?:ReturnType<typeof setInterval>;
  private readonly updates=new Map<number,Set<string>>();
  private catalogChanged=false;
  private running=false;
  private requested=false;
  private controller?:AbortController;
  private failures=0;
  private firstEdit=0;
  private localTimer?:ReturnType<typeof setTimeout>;
  private localChange=()=>{
    if(!this.firstEdit)this.firstEdit=Date.now();
    clearTimeout(this.localTimer);
    // Collect rapid pen strokes in one v1 file, without postponing a continuous session indefinitely.
    this.status(navigator.onLine?tr('等待同步'):tr('离线 · 等待同步'));
    this.localTimer=setTimeout(()=>{this.firstEdit=0;this.schedule();},Math.max(0,Math.min(800,5000-(Date.now()-this.firstEdit))));
  };
  private db:IDBDatabase;
  private subject:string;
  private status:(s:string)=>void;
  private changed:(updates:Map<number,Set<string>>)=>void;
  constructor(db:IDBDatabase,subject:string,status:(s:string)=>void,changed:(updates:Map<number,Set<string>>)=>void){
    this.db=db;this.subject=subject;this.status=status;this.changed=changed;
  }
  start(){
    this.controller=new AbortController();
    const opts={signal:this.controller.signal};
    window.addEventListener('write-local-change',this.localChange,opts);
    window.addEventListener('pagehide',this.schedule,opts);
    window.addEventListener('online',this.schedule,opts);
    window.addEventListener('offline',this.schedule,opts);
    window.addEventListener('focus',this.schedule,opts);
    this.periodic=setInterval(()=>{if(!document.hidden)this.schedule();},30000);
    this.schedule();
  }
  stop(){clearTimeout(this.localTimer);this.controller?.abort();clearTimeout(this.timer);clearInterval(this.periodic);this.grant=undefined;}
  schedule=()=>{
    if(this.controller?.signal.aborted)return;
    this.requested=true;
    this.status(navigator.onLine?tr('等待同步'):tr('离线 · 等待同步'));
    // Keep the first timer so continuous input cannot starve synchronization.
    if(!this.running && !this.timer)this.timer=setTimeout(()=>{this.timer=undefined;void this.run();},900);
  };
  private async fetch(url:string,init:RequestInit={}){
    const signal=this.controller!.signal;
    if(!this.grant || this.grant.expires<Date.now()+60000)this.grant=await api<Grant>('drive-token','POST');
    if(this.grant.subject!==this.subject || activeSubject()!==this.subject)throw Error(tr('Google 账户已经切换'));
    const parsed=new URL(url);
    if(parsed.origin!==google)throw Error('Drive 上传地址无效');
    const res=await fetch(url,{...init,credentials:'omit',cache:'no-store',redirect:'error',signal:AbortSignal.any([signal,AbortSignal.timeout(180000)]),
      headers:{...init.headers,Authorization:'Bearer '+this.grant.token}});
    if(!res.ok){
      if(res.status===401)this.grant=undefined;
      const reason=(await res.json().catch(()=>null))?.error?.errors?.[0]?.reason;
      throw Object.assign(Error(reason==='storageQuotaExceeded'?tr('Google Drive 空间不足'):reason==='accessNotConfigured'?tr('Google Cloud 项目尚未启用 Drive API'):
        res.status===403?tr('Google Drive 拒绝访问，请检查授权'):tr('Google Drive 暂时不可用')),{status:res.status});
    }
    return res;
  }
  private async apply(id:string,pack:Pack){
    this.controller!.signal.throwIfAborted();
    if(await applyPack(this.db,id,pack,this.updates))this.catalogChanged=true;
  }
  private async media(id:string){
    return this.fetch(base+'/files/'+encodeURIComponent(id)+'?alt=media');
  }
  // Indexes are optional accelerators, never authoritative. Match the exact
  // original bytes against Drive's checksum before acknowledging a source ID.
  private async readIndex(index:FileInfo,files:Map<string,FileInfo>){
    if(!index.size || Number(index.size)>8*1024*1024 || !globalThis.DecompressionStream)return;
    try{
      const body=(await this.media(index.id)).body;
      if(!body)return;
      const reader=body.pipeThrough(new DecompressionStream('gzip')).getReader();
      const chunks:BlobPart[]=[];
      let bytes=0;
      for(;;){
        const {value,done}=await reader.read();
        if(done)break;
        if((bytes+=value.byteLength)>12*1024*1024){await reader.cancel();return;}
        chunks.push(new Uint8Array(value));
      }
      const entries:Entry[]=JSON.parse(await new Blob(chunks).text());
      if(!Array.isArray(entries) || entries.length>chunkSize)return;
      for(const entry of entries){
        const original=files.get(entry.id);
        if(!original?.sha256Checksum || typeof entry.data!=='string' || entry.data.length>small)continue;
        if(await checksum(entry.data)!==original.sha256Checksum)continue;
        await this.apply(entry.id,JSON.parse(entry.data));
        files.delete(entry.id);
      }
    }catch{this.controller!.signal.throwIfAborted();} // Fall back to the original batches.
  }
  private async collect(files:FileInfo[],retry:Map<string,FileInfo>,initial=false){
    const pending=new Map(files.filter(f=>!f.trashed && f.name?.startsWith(prefix)).map(f=>[f.id,f]));
    if(initial){
      for(const index of files)if(!index.trashed && index.name?.startsWith(indexPrefix))await this.readIndex(index,pending);
    }
    const queue=[...pending.values()];
    let done=0;
    for(let i=0;i<queue.length;){
      // Large attachments run alone. Only small JSON downloads may overlap.
      const group=[queue[i++]];
      while(group.length<3 && Number(group[0].size)<=small && Number(queue[i]?.size)<=small)group.push(queue[i++]);
      const results=await Promise.allSettled(group.map(async f=>{
        if(await hasSeen(this.db,f.id))return;
        if(Number(f.size)>300*1024*1024){retry.set(f.id,f);return;}
        const response=await this.media(f.id);
        const text=await response.text();
        try{
          await this.apply(f.id,JSON.parse(text));
        }catch(error){
          this.controller!.signal.throwIfAborted();
          if(!(error instanceof SyntaxError || error instanceof InvalidPack))throw error;
          retry.set(f.id,f);return;
        }
        retry.delete(f.id);
      }));
      for(const result of results){
        done++;
        if(result.status==='rejected')throw result.reason;
      }
      if(queue.length>3)this.status(tr('正在恢复画板 {0} / {1}',done,queue.length));
    }
    if(retry.size || await readMeta(this.db,'retryFiles'))await writeMeta(this.db,'retryFiles',retry.size?[...retry.values()]:null);
  }
  private async rememberBatch(id:string,data:string){
    // Group only small, confirmed uploads. Older devices still see the v1 files.
    if(data.length>small || !globalThis.CompressionStream)return;
    const entries:Entry[]=await readMeta(this.db,'smallUploads') ?? [];
    entries.push({id,data});
    if(entries.length>=chunkSize){
      const json=new Blob([JSON.stringify(entries.slice(0,chunkSize))]);
      const compressed=await new Response(json.stream().pipeThrough(new CompressionStream('gzip'))).blob();
      if(compressed.size<json.size)await this.upload(indexPrefix,compressed);
      entries.splice(0,chunkSize);
    }
    await writeMeta(this.db,'smallUploads',entries);
  }
  private async pull(){
    let token=await readMeta(this.db,'cursor');
    const retry=new Map<string,FileInfo>();
    if(token){
      const errors:FileInfo[]=await readMeta(this.db,'retryFiles') ?? [];
      if(errors.length)await this.collect(errors,retry);
    }
    if(!token){
      const start=await (await this.fetch(base+'/changes/startPageToken')).json();
      let page='';const files:FileInfo[]=[];
      do{
        const q=new URLSearchParams({spaces:'appDataFolder',q:"trashed = false and name contains 'miles-write-'",pageSize:'1000',fields:'nextPageToken,incompleteSearch,files(id,name,size,trashed,sha256Checksum)'});
        if(page)q.set('pageToken',page);
        const list=await (await this.fetch(base+'/files?'+q)).json();
        if(list.incompleteSearch)throw Error('Drive 列表尚未完整');
        files.push(...list.files);
        page=list.nextPageToken;
      }while(page);
      await this.collect(files,retry,true);
      token=start.startPageToken;
    }
    for(;;){
      const q=new URLSearchParams({spaces:'appDataFolder',pageToken:token,fields:'nextPageToken,newStartPageToken,changes(removed,file(id,name,size,trashed))'});
      let res:Response;
      try{res=await this.fetch(base+'/changes?'+q);}catch(e){if((e as {status:number}).status===410)await writeMeta(this.db,'cursor',null);throw e;}
      const list=await res.json();
      await this.collect(list.changes.flatMap((e:{removed:boolean;file?:FileInfo})=>!e.removed && e.file?[e.file]:[]),retry);
      token=list.nextPageToken || list.newStartPageToken;
      if(!token)throw Error('Drive 同步游标无效');
      await writeMeta(this.db,'cursor',token);
      if(!list.nextPageToken)return retry.size;
    }
  }
  private async upload(name:string,data:string|Blob):Promise<string>{
    const bytes=new Blob([data]).size,type=typeof data==='string'?'application/json':'application/gzip';
    const begin=await this.fetch(google+'/upload/drive/v3/files?uploadType=resumable&fields=id',{method:'POST',
      headers:{'Content-Type':'application/json','X-Upload-Content-Type':type,'X-Upload-Content-Length':String(bytes)},
      body:JSON.stringify({name:name+crypto.randomUUID()+(typeof data==='string'?'.json':'.json.gz'),parents:['appDataFolder'],mimeType:type})});
    const location=begin.headers.get('Location');
    if(!location)throw Error('Drive 未返回上传地址');
    const end=await this.fetch(location,{method:'PUT',headers:{'Content-Type':type},body:data});
    const {id}=await end.json();
    if(typeof id!=='string' || !id)throw Error('Drive 尚未确认写入');
    return id;
  }
  private async push(){
    while(true){
      const pack=await pendingPack(this.db);
      if(!pack.changes.length)return;
      const data=JSON.stringify(pack);
      const id=await this.upload(prefix,data);
      await applyPack(this.db,id,pack);
      if(!pack.changes.some(c=>c.value && 'tool' in c.value && c.value.tool==='document'))
        await this.rememberBatch(id,data).catch(()=>{}); // Indexing never gates the durable write.
    }
  }
  private async run(){
    if(this.running || this.controller?.signal.aborted)return;
    this.running=true;this.requested=false;
    try{
      if(!navigator.onLine){this.status(tr('离线 · 等待同步'));return;}
      this.status(tr('正在同步到 Google Drive'));
      const cycle=async()=>{
        const failed=await this.pull();await this.push();
        if(failed)throw Error(tr('有 {0} 批更改无法读取，已保留进度，将自动重试',failed));
      };
      if(navigator.locks)await navigator.locks.request('write-drive:'+this.db.name,{signal:this.controller?.signal},cycle);
      else await cycle();
      this.failures=0;this.status(tr('已同步到 Google Drive'));
    }catch(e){
      if(this.controller?.signal.aborted)return;
      this.failures++;this.status((e instanceof TypeError?tr('网络中断'):tr((e as Error).message))+tr(' · 待同步'));
    }finally{
      if(this.catalogChanged){
        if(!this.controller?.signal.aborted)this.changed(this.updates);
        this.updates.clear();this.catalogChanged=false;
      }
      this.running=false;
      if(this.requested && !this.controller?.signal.aborted)this.schedule();
      else if(this.failures && !this.controller?.signal.aborted && navigator.onLine)
        this.timer=setTimeout(()=>{this.timer=undefined;void this.run();},Math.min(60000,3000*2**Math.min(this.failures,5)));
    }
  }
}
