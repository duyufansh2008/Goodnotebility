import {tr} from './i18n.ts';
import {scoped} from './access';
import type {DocumentItem} from './documents';

export type Turn={id:string;question:string;answer:string;output:string|DocumentItem};
export type Conversation={id:string;updated:number;turns:Turn[]};

async function historyStore<T>(mode:IDBTransactionMode,run:(store:IDBObjectStore)=>()=>T):Promise<T>{
  const db=await new Promise<IDBDatabase>((resolve,reject)=>{
    const request=indexedDB.open(scoped('miles-write-assistant-history'),1);
    request.onupgradeneeded=()=>request.result.createObjectStore('conversations',{keyPath:'id'});
    request.onsuccess=()=>resolve(request.result);
    request.onerror=()=>reject(request.error);
  });
  try{
    return await new Promise<T>((resolve,reject)=>{
      const tx=db.transaction('conversations',mode);
      tx.onabort=()=>reject(tx.error ?? Error(tr("对话记录操作失败")));
      const result=run(tx.objectStore('conversations'));
      tx.oncomplete=()=>resolve(result());
    });
  }finally{db.close();}
}

export function loadConversations(){
  return historyStore('readonly',store=>{
    const request=store.getAll();
    return ()=>(request.result as Conversation[]).sort((a,b)=>b.updated-a.updated);
  });
}

export function loadConversation(id:string){
  return historyStore('readonly',store=>{
    const request=store.get(id);
    return ()=>request.result as Conversation|undefined;
  });
}

export function saveTurn(id:string,turn:Turn){
  return historyStore('readwrite',store=>{
    const request=store.get(id);
    // Append only the new answer, so a deletion from another tab cannot restore previous turns.
    request.onsuccess=()=>{
      const previous=request.result as Conversation|undefined;
      store.put({id,updated:Date.now(),turns:[...(previous?.turns ?? []),turn]} satisfies Conversation);
    };
    return ()=>undefined;
  });
}

export function deleteConversation(id:string){
  return historyStore('readwrite',store=>{
    store.delete(id);
    return ()=>undefined;
  });
}
