import type { Stroke } from './ink';

export function openNotebook(): Promise<IDBDatabase> {
  return new Promise((resolve,reject)=>{
    const req=indexedDB.open('miles-write-notebook',1);
    req.onupgradeneeded=()=>{req.result.createObjectStore('strokes',{keyPath:'id'});};
    req.onsuccess=()=>resolve(req.result); req.onerror=()=>reject(req.error);
    req.onblocked=()=>reject(Error('请关闭其他画布标签页后重试'));
  });
}
export function readNotebook(db: IDBDatabase): Promise<Stroke[]> {
  return new Promise((resolve,reject)=>{
    const req=db.transaction('strokes').objectStore('strokes').getAll();
    req.onsuccess=()=>resolve(req.result); req.onerror=()=>reject(req.error);
  });
}
export function saveChange(db: IDBDatabase, strokes: Stroke[], visible: boolean): Promise<void> {
  return new Promise((resolve,reject)=>{
    const tx=db.transaction('strokes','readwrite'), store=tx.objectStore('strokes');
    for (const s of strokes) { if(visible) store.put(s); else store.delete(s.id); }
    tx.oncomplete=()=>resolve(); tx.onabort=()=>reject(tx.error || Error('保存失败'));
  });
}
