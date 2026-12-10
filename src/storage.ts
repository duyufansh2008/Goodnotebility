import type { DocumentItem } from './documents';
import type { Item } from './ink';

export function openBoards():Promise<IDBDatabase>{
  return new Promise((resolve,reject)=>{
    const req=indexedDB.open('miles-write-boards',1);
    req.onupgradeneeded=()=>{
      req.result.createObjectStore('boards',{autoIncrement:true}).add(true,1);
      req.result.createObjectStore('strokes');
    };
    req.onsuccess=()=>resolve(req.result);req.onerror=()=>reject(req.error);
  });
}
export function listBoards(db:IDBDatabase):Promise<{ids:number[];titles:Record<number,string>}>{
  return new Promise((resolve,reject)=>{
    const tx=db.transaction('boards'),store=tx.objectStore('boards');
    const keys=store.getAllKeys(),values=store.getAll();
    tx.oncomplete=()=>{
      const ids=keys.result as number[],titles:Record<number,string>={};
      ids.forEach((id,i)=>{if(typeof values.result[i]==='string')titles[id]=values.result[i];});
      resolve({ids,titles});
    };
    tx.onabort=()=>reject(tx.error);
  });
}
export function titleBoard(db:IDBDatabase,id:number,title:string,replace:boolean):Promise<void>{
  return new Promise((resolve,reject)=>{
    const tx=db.transaction('boards','readwrite'),store=tx.objectStore('boards'),req=store.get(id);
    req.onsuccess=()=>{if(req.result!==undefined && (replace || req.result===true))store.put(title,id);};
    tx.oncomplete=()=>resolve();tx.onabort=()=>reject(tx.error);
  });
}
// Match the stored version so a delayed naming response cannot restore a deleted or renamed file.
export function titleDocument(db:IDBDatabase,board:number,doc:DocumentItem,name:string):Promise<boolean>{
  return new Promise((resolve,reject)=>{
    const tx=db.transaction('strokes','readwrite'),store=tx.objectStore('strokes'),key=board>1?[board,doc.id]:doc.id;
    const req=store.get(key);let changed=false;
    req.onsuccess=()=>{
      const value=req.result;
      if(value?.tool!=='document' || value.name!==doc.name)return;
      value.name=name;
      if(board>1)store.put(value,key);else store.put(value);
      changed=true;
    };
    tx.oncomplete=()=>resolve(changed);tx.onabort=()=>reject(tx.error);
  });
}
export function createBoard(db:IDBDatabase,doc?:DocumentItem):Promise<number>{
  return new Promise((resolve,reject)=>{
    const tx=db.transaction(['boards','strokes'],'readwrite');
    const key=tx.objectStore('boards').add(true);
    if(doc)key.onsuccess=()=>tx.objectStore('strokes').add(doc,[key.result,doc.id]);
    tx.oncomplete=()=>resolve(Number(key.result));tx.onabort=()=>reject(tx.error || Error('新画板保存失败'));
  });
}
export function openNotebook(changes:boolean|'shared'=false,board=1): Promise<IDBDatabase> {
  if(board>1)return openBoards();
  return new Promise((resolve,reject)=>{
    const req=indexedDB.open(changes==='shared'?'miles-write-shared-cache':changes?'miles-write-changes':'miles-write-notebook',1);
    req.onupgradeneeded=()=>{
      req.result.createObjectStore('strokes',{keyPath:'id'});
      if(changes===true)req.result.createObjectStore('published');
    };
    req.onsuccess=()=>resolve(req.result); req.onerror=()=>reject(req.error);
    req.onblocked=()=>reject(Error('请关闭其他画布标签页后重试'));
  });
}
export function readNotebook(db: IDBDatabase,board=1): Promise<Item[]> {
  return new Promise((resolve,reject)=>{
    const req=db.transaction('strokes').objectStore('strokes').getAll(board>1?IDBKeyRange.bound([board],[board+1],false,true):undefined);
    req.onsuccess=()=>{for(const item of req.result)if(item.tool==='text' || item.tool==='document')delete item.points;resolve(req.result);}; req.onerror=()=>reject(req.error);
  });
}
export function saveChange(db:IDBDatabase,changes:[string,Item|null][],board=1):Promise<void> {
  return new Promise((resolve,reject)=>{
    const tx=db.transaction('strokes','readwrite'), store=tx.objectStore('strokes');
    for(const [id,item] of changes){
      // Older open tabs iterate every record's pen samples. Text contributes no ink in those clients.
      if(board>1){if(item)store.put(item,[board,id]);else store.delete([board,id]);}
      else if(item)store.put((item.tool==='text' || item.tool==='document') && db.name==='miles-write-notebook' ? {...item,points:[]} : item);
      else store.delete(id);
    }
    tx.oncomplete=()=>resolve();tx.onabort=()=>reject(tx.error || Error('保存失败'));
  });
}
