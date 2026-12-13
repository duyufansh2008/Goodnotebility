import {activeSubject,api,googleLogin} from '../app/access';
import {localFileLimit} from '../documents/documents';
import {tr} from '../locales/i18n';
import {noteItems} from '../documents/notability';
import {addPersonal,request,readMeta} from '../storage/personal-store';

const root='https://www.googleapis.com/drive/v3/files';
const folder='application/vnd.google-apps.folder';
type Entry={id:string;name:string;mimeType:string;size?:string;sha256Checksum?:string;modifiedTime:string};
type Grant={subject:string;token:string;expires:number};
const failed=()=>Error(tr('无法读取 Google Drive，请检查网络和授权后重试'));

export async function importNotes(db:IDBDatabase,progress:(text:string)=>void,signal:AbortSignal,resumed:boolean){
  const owner=activeSubject();
  let grant:Grant|undefined;
  function check(){
    signal.throwIfAborted();
    if(!owner || owner!==activeSubject())throw Error(tr('Google 账户已经切换'));
  }
  async function authorize(){
    check();
    if(!grant || grant.expires<Date.now()+60000){
      const value=await api<Grant|{authorize:true}>('notability-token','POST');
      check();
      if('authorize' in value){
        if(resumed || grant)throw failed();
        await googleLogin('notability');
        return;
      }
      if(value.subject!==owner || !value.token)throw failed();
      grant=value;
    }
    return grant.token;
  }
  if(!await authorize())return;
  async function get(path:string){
    const token=await authorize();
    if(!token)throw failed();
    const response=await fetch(root+path,{headers:{Authorization:'Bearer '+token},credentials:'omit',
      cache:'no-store',redirect:'error',signal:AbortSignal.any([signal,AbortSignal.timeout(120000)])});
    if(!response.ok)throw failed();
    return response;
  }
  const folders=[''],files:Entry[]=[],seen=new Set<string>();
  for(const id of folders){
    const q='trashed = false and '+(id?"'"+id+"' in parents":"mimeType = '"+folder+"' and name = 'Notability'");
    const params=new URLSearchParams({spaces:'drive',q,pageSize:'1000',
      fields:'nextPageToken,incompleteSearch,files(id,name,mimeType,size,modifiedTime,sha256Checksum)'});
    const pages=new Set<string>();
    for(;;){
      const page=await (await get('?'+params)).json();
      if(page.incompleteSearch || !Array.isArray(page.files))throw failed();
      for(const entry of page.files as Entry[]){
        if(!/^[\w-]+$/.test(entry.id) || seen.has(entry.id))continue;
        seen.add(entry.id);
        if(entry.mimeType===folder)folders.push(entry.id);
        else if(id && /\.(note|pdf)$/i.test(entry.name))files.push(entry);
      }
      if(!page.nextPageToken)break;
      if(pages.has(page.nextPageToken))throw failed();
      pages.add(page.nextPageToken);
      params.set('pageToken',page.nextPageToken);
    }
  }
  if(!files.length)return tr('未找到备份，请检查 Google Drive 的 Notability 文件夹');
  let imported=0,skipped=0;
  const errors:string[]=[];
  for(const [index,file] of files.entries()){
    check();
    progress(tr('正在导入 {0}/{1} · {2}',index+1,files.length,file.name));
    const size=Number(file.size);
    const source='notability:'+file.id+':'+(file.sha256Checksum || file.modifiedTime);
    try{
      if(!Number.isSafeInteger(size) || size<1 || size>localFileLimit || !(file.sha256Checksum || file.modifiedTime))throw failed();
      const prior=await readMeta(db,source);
      if(prior){
        const board=await request(db.transaction('boards').objectStore('boards').get(prior));
        if(board && !board.deleted){skipped++;continue;}
      }
      const response=await get('/'+file.id+'?alt=media');
      const bytes=await response.arrayBuffer();
      if(bytes.byteLength!==size)throw failed();
      if(file.sha256Checksum){
        const digest=new Uint8Array(await crypto.subtle.digest('SHA-256',bytes));
        if(Array.from(digest,c=>c.toString(16).padStart(2,'0')).join('')!==file.sha256Checksum)throw failed();
      }
      check();
      const items=await noteItems(new File([bytes],file.name),progress);
      check();
      await addPersonal(db,items,file.name.slice(0,100),source);
      imported++;
    }catch{
      check();
      errors.push(file.name);
    }
  }
  const result=tr('已导入 {0} 份，跳过 {1} 份，失败 {2} 份',imported,skipped,errors.length);
  return errors.length?result+' · '+errors.slice(0,3).join('、')+' · '+tr('请检查文件大小或尝试 PDF 备份'):result;
}
