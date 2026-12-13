import type {Item} from '../ink/ink';
import {validateBackup} from '../ink/ink';
import {activeSubject,scoped} from '../app/access';
import {tr} from '../locales/i18n';

import {voicePrefix} from '../voice/recording.ts';
type Board={uuid:string;title:string;manual:boolean;deleted?:true;recovery?:true};
type Stamp={n:number;writer:string};
type Key=[string,string];
export type Change={key:Key;stamp:Stamp;value:Item|Board|null};
export type Pack={format:'miles-write-drive';version:1;changes:Change[]};
const stores=['boards','strokes','versions','pending','meta','seen'];
export const isPersonal=(db:IDBDatabase)=>db.objectStoreNames.contains('versions');
export function request<T>(r:IDBRequest<T>):Promise<T>{
  return new Promise((resolve,reject)=>{r.onsuccess=()=>resolve(r.result);r.onerror=()=>reject(r.error);});
}
async function transaction<T>(db:IDBDatabase,names:string[],mode:IDBTransactionMode,run:(tx:IDBTransaction)=>Promise<T>){
  const tx=db.transaction(names,mode);
  const done=new Promise<void>((ok,fail)=>{tx.oncomplete=()=>ok();tx.onabort=()=>fail(tx.error || Error('本机保存失败'));});
  try{const [result]=await Promise.all([run(tx),done]);return result;}catch(e){try{tx.abort();}catch{}throw e;}
}
export function openPersonal(){
  if(!activeSubject())throw Error('请先登录');
  const req=indexedDB.open(scoped('miles-write-personal'),1);
  req.onupgradeneeded=()=>{
    const db=req.result;
    const boards=db.createObjectStore('boards',{autoIncrement:true});
    boards.createIndex('uuid','uuid',{unique:true});
    boards.add({uuid:'home',title:'',manual:false},1);
    for(const name of stores.slice(1))db.createObjectStore(name);
  };
  return request(req);
}
const writer=()=>crypto.randomUUID();
function notify(db:IDBDatabase){window.dispatchEvent(new CustomEvent('write-local-change',{detail:db.name}));}
async function stamp(tx:IDBTransaction,board:Board,ids:string[]){
  // The reserved local namespace covers both recordings and their deletion records.
  ids=ids.filter(id=>!id.startsWith(voicePrefix));
  if(board.recovery || !ids.length)return;
  const meta=tx.objectStore('meta');
  const n=(await request(meta.get('clock')) || 0)+1;
  const version={n,writer:writer()};
  meta.put(n,'clock');
  for(const id of ids){
    tx.objectStore('versions').put(version,[board.uuid,id]);
    tx.objectStore('pending').put(version,[board.uuid,id]);
  }
}
const boardKeys=(id:number|string)=>IDBKeyRange.bound([id],[id,[]],false,true);
function tombstone(uuid:string):Board{return {uuid,title:'',manual:true,deleted:true};}
function eraseBoard(tx:IDBTransaction,id:IDBValidKey,uuid:string){
  tx.objectStore('boards').put(tombstone(uuid),id);
  tx.objectStore('strokes').delete(boardKeys(Number(id)));
  tx.objectStore('versions').delete(boardKeys(uuid));
  tx.objectStore('pending').delete(boardKeys(uuid));
}
export async function deletePersonal(db:IDBDatabase,id:number){
  await transaction(db,stores,'readwrite',async tx=>{
    const board:Board|undefined=await request(tx.objectStore('boards').get(id));
    if(!board || board.deleted)return;
    eraseBoard(tx,id,board.uuid);
    if(board.recovery)tx.objectStore('boards').delete(id);
    else await stamp(tx,board,['']);
  });
  notify(db);
}
export async function keepRecovery(db:IDBDatabase,id:number){
  await transaction(db,stores,'readwrite',async tx=>{
    const boards=tx.objectStore('boards'),board:Board=await request(boards.get(id));
    if(!board?.recovery)return;
    delete board.recovery;
    boards.put(board,id);
    const keys=await request(tx.objectStore('strokes').getAllKeys(boardKeys(id)));
    await stamp(tx,board,['',...keys.map(key=>String((key as IDBValidKey[])[1]))]);
  });
  notify(db);
}
export async function editPersonal(db:IDBDatabase,id:number,changes:[string,Item|null][]){
  await transaction(db,stores,'readwrite',async tx=>{
    const board:Board=await request(tx.objectStore('boards').get(id));
    if(!board || board.deleted)throw Error(tr('画板不存在'));
    const strokes=tx.objectStore('strokes');
    for(const [key,item] of changes){if(item)strokes.put(item,[id,key]);else strokes.delete([id,key]);}
    await stamp(tx,board,changes.map(([key])=>key));
  });notify(db);
}
export async function nameDocument(db:IDBDatabase,id:number,doc:Item & {name:string},title:string){
  const changed=await transaction(db,stores,'readwrite',async tx=>{
    const board:Board|undefined=await request(tx.objectStore('boards').get(id));
    if(!board || board.deleted)return false;
    const strokes=tx.objectStore('strokes'),key=[id,doc.id],saved=await request(strokes.get(key));
    if(saved?.tool!=='document' || saved.name!==doc.name)return false;
    saved.name=title;strokes.put(saved,key);
    await stamp(tx,board,[doc.id]);return true;
  });if(changed)notify(db);return changed;
}
export async function namePersonal(db:IDBDatabase,id:number,title:string,manual=false){
  await transaction(db,stores,'readwrite',async tx=>{
    const boards=tx.objectStore('boards'),board:Board=await request(boards.get(id));
    if(!board || board.deleted){
      if(manual)throw Error(tr('画板不存在'));
      return;
    }
    if(!manual && (board.title || board.manual))return;
    board.title=title;board.manual=manual;boards.put(board,id);await stamp(tx,board,['']);
  });notify(db);
}
export async function addPersonal(db:IDBDatabase,items:Item[],title='',source?:string){
  const id=await transaction(db,stores,'readwrite',async tx=>{
    const meta=tx.objectStore('meta');
    if(source){
      const prior=await request(meta.get(source));
      if(prior){
        if(source.startsWith('legacy:'))return Number(prior);
        const saved=await request(tx.objectStore('boards').get(prior));
        if(saved && !saved.deleted)return Number(prior);
      }
    }
    const board:Board={uuid:writer(),title,manual:!!title};
    const id=Number(await request(tx.objectStore('boards').add(board)));
    for(const item of items)tx.objectStore('strokes').put(item,[id,item.id]);
    await stamp(tx,board,['',...items.map(i=>i.id)]);
    if(source)meta.put(id,source);
    return id;
  });notify(db);return id;
}
export async function pendingPack(db:IDBDatabase):Promise<Pack>{
  const changes=await transaction(db,stores,'readonly',async tx=>{
    const keys=await request(tx.objectStore('pending').getAllKeys(undefined,48)) as Key[],changes:Change[]=[];
    for(const key of keys){
      const boards=tx.objectStore('boards');
      const id=await request(boards.index('uuid').getKey(key[0]));
      if(id===undefined)throw Error('缺少画板');
      const stamp:Stamp=await request(tx.objectStore('pending').get(key));
      const value=key[1]?await request(tx.objectStore('strokes').get([id,key[1]])):await request(boards.get(id));
      if(key[1].startsWith(voicePrefix) || value?.kind==='recording' || value?.voice)throw Error('Local recording in sync queue');
      changes.push({key,stamp,value:value ?? null});
      if(value?.tool==='document')break;
    }
    return changes;
  });
  return {format:'miles-write-drive',version:1,changes};
}
const uuid=(s:unknown)=>typeof s==='string' && /^[\da-f]{8}-[\da-f]{4}-4[\da-f]{3}-[89ab][\da-f]{3}-[\da-f]{12}$/i.test(s);
export function validatePack(pack:Pack){
  if(pack?.format!=='miles-write-drive' || pack.version!==1 || !Array.isArray(pack.changes) || pack.changes.length>48)throw Error('Drive 画板格式无效');
  for(const {key,stamp,value} of pack.changes){
    if(!Array.isArray(key) || key.length!==2 || !(key[0]==='home' || uuid(key[0])) || typeof key[1]!=='string' ||
      key[1].startsWith(voicePrefix) || !/^[\w-]{0,96}$/.test(key[1]) || !Number.isSafeInteger(stamp?.n) || stamp.n<1 || stamp.n>=Number.MAX_SAFE_INTEGER || !uuid(stamp.writer))throw Error('Drive 更改记录无效');
    if(!key[1]){
      const b=value as Board;
      if(b?.uuid!==key[0] || b.recovery!==undefined || typeof b.title!=='string' || b.title.length>100 || typeof b.manual!=='boolean' || (b.deleted!==undefined && b.deleted!==true))throw Error('Drive 画板记录无效');
    }else if(value!==null){
      if((value as Item).id!==key[1])throw Error('Drive 对象标识无效');
      validateBackup({format:'miles-write',version:4,strokes:[value]});
    }
  }
}
const compare=(a:Stamp,b:Stamp)=>a.n-b.n || (a.writer<b.writer?-1:a.writer===b.writer?0:1);
export class InvalidPack extends Error{}
export async function applyPack(db:IDBDatabase,file:string,pack:Pack,updates?:Map<number,Set<string>>){
  try{validatePack(pack);}catch{throw new InvalidPack('Drive 画板格式无效');}
  return transaction(db,stores,'readwrite',async tx=>{
    const seen=tx.objectStore('seen');
    if(await request(seen.get(file)))return false;
    const boards=tx.objectStore('boards'),versions=tx.objectStore('versions'),pending=tx.objectStore('pending'),meta=tx.objectStore('meta');
    let clock=await request(meta.get('clock')) || 0,changed=false;
    for(const {key,stamp,value} of pack.changes){
      const [uuid,item]=key;
      let id=await request(boards.index('uuid').getKey(uuid));
      const current:Board|undefined=id===undefined?undefined:await request(boards.get(id));
      clock=Math.max(stamp.n,clock);
      // A board UUID is never reused. Deletion beats both older batches and offline edits.
      if(!item && (value as Board).deleted){
        if(id===undefined){boards.add(tombstone(uuid));changed=true;}
        else if(!current?.deleted){
          const localAudio=IDBKeyRange.bound([id,voicePrefix],[id,voicePrefix+'\uffff']);
          if(current && (await request(pending.count(boardKeys(uuid))) || await request(tx.objectStore('strokes').count(localAudio)))){
            // Keep the open local board and its strokes under a fresh identity.
            // Only an explicit choice in Settings may publish this copy.
            boards.put({uuid:writer(),title:(tr('本机恢复副本')+' · '+(current.title || id)).slice(0,100),manual:true,recovery:true},id);
            boards.add(tombstone(uuid));
            versions.delete(boardKeys(uuid));pending.delete(boardKeys(uuid));
          }else eraseBoard(tx,id,uuid);
          changed=true;
        }
        else pending.delete(key);
        continue;
      }
      if(current?.deleted)continue;
      if(id===undefined){id=await request(boards.add({uuid,title:'',manual:false}));changed=true;}
      const prev=await request(versions.get(key)) as Stamp|undefined;
      const order=prev?compare(stamp,prev):1;
      if(order===0){pending.delete(key);continue;}
      // A user-chosen title always wins over an automatic suggestion from another device.
      if(!item){
        const b=current ?? {manual:false},incoming=value as Board;
        if((b.manual && !incoming.manual) || (b.manual===incoming.manual && order<0))continue;
        boards.put(incoming,id);
      }else{
        if(order<0)continue;
        const strokes=tx.objectStore('strokes');
        if(value===null)strokes.delete([id,item]);else strokes.put(value,[id,item]);
      }
      if(item && updates){
        const ids=updates.get(Number(id)) ?? new Set<string>();
        ids.add(item);updates.set(Number(id),ids);
      }
      changed=true;versions.put(stamp,key);pending.delete(key);
    }
    meta.put(clock,'clock');seen.put(true,file);return changed;
  });
}
export function hasSeen(db:IDBDatabase,file:string){return request(db.transaction('seen').objectStore('seen').get(file));}
export function readMeta(db:IDBDatabase,key:string){return request(db.transaction('meta').objectStore('meta').get(key));}
export function writeMeta(db:IDBDatabase,key:string,value:unknown){return transaction(db,['meta'],'readwrite',async tx=>{tx.objectStore('meta').put(value,key);});}
