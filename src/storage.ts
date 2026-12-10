import type { DocumentItem } from './documents';
import type { Item } from './ink';
import type { TextItem } from './text';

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
export function listBoards(db:IDBDatabase):Promise<number[]>{
  return new Promise((resolve,reject)=>{
    const req=db.transaction('boards').objectStore('boards').getAllKeys();
    req.onsuccess=()=>resolve(req.result as number[]);req.onerror=()=>reject(req.error);
  });
}
export function createBoard(db:IDBDatabase,doc:DocumentItem):Promise<number>{
  return new Promise((resolve,reject)=>{
    const tx=db.transaction(['boards','strokes'],'readwrite');
    const key=tx.objectStore('boards').add(true);
    key.onsuccess=()=>tx.objectStore('strokes').add(doc,[key.result,doc.id]);
    tx.oncomplete=()=>resolve(Number(key.result));tx.onabort=()=>reject(tx.error || Error('新画板保存失败'));
  });
}
export function openNotebook(changes=false,board=1): Promise<IDBDatabase> {
  if(board>1)return openBoards();
  return new Promise((resolve,reject)=>{
    const req=indexedDB.open(changes?'miles-write-changes':'miles-write-notebook',1);
    req.onupgradeneeded=()=>{
      req.result.createObjectStore('strokes',{keyPath:'id'});
      if(changes)req.result.createObjectStore('published');
    };
    req.onsuccess=()=>resolve(req.result); req.onerror=()=>reject(req.error);
    req.onblocked=()=>reject(Error('请关闭其他画布标签页后重试'));
  });
}
// A publication receipt survives a user's deletion. Two tabs can open the same edition atomically.
export function publishNotes(db:IDBDatabase,notes:TextItem[]):Promise<void> {
  return new Promise((resolve,reject)=>{
    const tx=db.transaction(['published','strokes'],'readwrite'), seen=tx.objectStore('published');
    for(const item of notes){
      const req=seen.getKey(item.id);
      req.onsuccess=()=>{if(req.result===undefined){tx.objectStore('strokes').add(item);seen.put(true,item.id);}};
    }
    tx.oncomplete=()=>resolve();tx.onabort=()=>reject(tx.error);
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
