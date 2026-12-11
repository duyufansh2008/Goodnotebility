import {tr} from './i18n';
import {api,activeSubject} from './access';
import {applyPack,hasSeen,pendingPack,readMeta,writeMeta,type Pack} from './personal-store';

const google='https://www.googleapis.com',base=google+'/drive/v3';
const prefix='miles-write-v1-';
type Grant={token:string;subject:string;expires:number};
type FileInfo={id:string;name:string;size?:string;trashed?:boolean};

// Files are immutable batches. A retry can repeat a batch without repeating an edit.
export class DriveSync{
  private grant?:Grant;
  private timer?:ReturnType<typeof setTimeout>;
  private periodic?:ReturnType<typeof setInterval>;
  private running=false;
  private requested=false;
  private controller?:AbortController;
  private failures=0;
  private db:IDBDatabase;
  private subject:string;
  private status:(s:string)=>void;
  private changed:()=>void;
  constructor(db:IDBDatabase,subject:string,status:(s:string)=>void,changed:()=>void){
    this.db=db;this.subject=subject;this.status=status;this.changed=changed;
  }
  start(){
    this.controller=new AbortController();
    const opts={signal:this.controller.signal};
    window.addEventListener('write-local-change',this.schedule,opts);
    window.addEventListener('online',this.schedule,opts);
    window.addEventListener('offline',this.schedule,opts);
    window.addEventListener('focus',this.schedule,opts);
    this.periodic=setInterval(()=>{if(!document.hidden)this.schedule();},30000);
    this.schedule();
  }
  stop(){this.controller?.abort();clearTimeout(this.timer);clearInterval(this.periodic);this.grant=undefined;}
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
  private async pullFile(f:FileInfo){
    if(!f.name?.startsWith(prefix) || f.trashed || await hasSeen(this.db,f.id))return;
    if(Number(f.size)>300*1024*1024)throw Error('云端更改文件超过读取上限');
    const res=await this.fetch(base+'/files/'+encodeURIComponent(f.id)+'?alt=media');
    const pack:Pack=await res.json();
    this.controller!.signal.throwIfAborted();
    if(await applyPack(this.db,f.id,pack))this.changed();
  }
  private async pull(){
    let token=await readMeta(this.db,'cursor');
    if(!token){
      const start=await (await this.fetch(base+'/changes/startPageToken')).json();
      let page='';
      do{
        const q=new URLSearchParams({spaces:'appDataFolder',q:"trashed = false and name contains 'miles-write-v1-'",pageSize:'1000',fields:'nextPageToken,incompleteSearch,files(id,name,size,trashed)'});
        if(page)q.set('pageToken',page);
        const list=await (await this.fetch(base+'/files?'+q)).json();
        if(list.incompleteSearch)throw Error('Drive 列表尚未完整');
        for(const f of list.files)await this.pullFile(f);
        page=list.nextPageToken;
      }while(page);
      token=start.startPageToken;
    }
    for(;;){
      const q=new URLSearchParams({spaces:'appDataFolder',pageToken:token,fields:'nextPageToken,newStartPageToken,changes(removed,file(id,name,size,trashed))'});
      let res:Response;
      try{res=await this.fetch(base+'/changes?'+q);}catch(e){if((e as {status:number}).status===410)await writeMeta(this.db,'cursor',null);throw e;}
      const list=await res.json();
      for(const entry of list.changes)if(!entry.removed && entry.file)await this.pullFile(entry.file);
      token=list.nextPageToken || list.newStartPageToken;
      if(!token)throw Error('Drive 同步游标无效');
      await writeMeta(this.db,'cursor',token);
      if(!list.nextPageToken)return;
    }
  }
  private async push(){
    while(true){
      const pack=await pendingPack(this.db);
      if(!pack.changes.length)return;
      const data=JSON.stringify(pack);
      const bytes=new Blob([data]).size;
      const begin=await this.fetch(google+'/upload/drive/v3/files?uploadType=resumable&fields=id',{method:'POST',
        headers:{'Content-Type':'application/json','X-Upload-Content-Type':'application/json','X-Upload-Content-Length':String(bytes)},
        body:JSON.stringify({name:prefix+crypto.randomUUID()+'.json',parents:['appDataFolder'],mimeType:'application/json'})});
      const location=begin.headers.get('Location');
      if(!location)throw Error('Drive 未返回上传地址');
      const end=await this.fetch(location,{method:'PUT',headers:{'Content-Type':'application/json'},body:data});
      const {id}=await end.json();
      if(typeof id!=='string' || !id)throw Error('Drive 尚未确认写入');
      await applyPack(this.db,id,pack);
    }
  }
  private async run(){
    if(this.running || this.controller?.signal.aborted)return;
    this.running=true;this.requested=false;
    try{
      if(!navigator.onLine){this.status(tr('离线 · 等待同步'));return;}
      this.status(tr('正在同步到 Google Drive'));
      await this.pull();await this.push();
      this.failures=0;this.status(tr('已同步到 Google Drive'));
    }catch(e){
      if(this.controller?.signal.aborted)return;
      this.failures++;this.status((e instanceof TypeError?tr('网络中断'):tr((e as Error).message))+tr(' · 待同步'));
    }finally{
      this.running=false;
      if(this.requested && !this.controller?.signal.aborted)this.schedule();
      else if(this.failures && !this.controller?.signal.aborted && navigator.onLine)
        this.timer=setTimeout(()=>{this.timer=undefined;void this.run();},Math.min(60000,3000*2**Math.min(this.failures,5)));
    }
  }
}
