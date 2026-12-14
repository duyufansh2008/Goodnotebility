import {tr} from '../locales/i18n.ts';
import {splitAnswer} from './intelligent-answer';
import {scoped} from '../app/access';
import type {DocumentItem} from '../documents/documents';

export type Source={id:string;page:number;label:string};
export type Turn={sources?:Source[];edit?:boolean;id:string;question:string;answer:string;output:string|DocumentItem};
// The gateway accepts three pairs. Preserve the problem statement and the
// latest correction alongside the most recent exchange in longer threads.
export function tutorHistory(turns:Turn[],includeFiles:boolean){
  if(!includeFiles)return [];
  let selected=turns;
  if(turns.length>3){
    let middle=turns.length-2;
    for(let i=middle;i>0;i--){
      if(/更正|纠正|糾正|改成|改为|改為|不是|错了|錯了|应为|應為|\b(?:correction|actually|instead|i meant|should be)\b/i.test(turns[i].question)){
        middle=i;break;
      }
    }
    selected=[turns[0],turns[middle],turns[turns.length-1]];
  }
  return selected.flatMap(t=>{
    const text=splitAnswer(t.answer).text;
    const rows=typeof t.output!=='string' && t.output.rows?'\n'+JSON.stringify(t.output.rows):'';
    return [{role:'user',content:(t.question || tr("解释这张画布")).slice(0,2000)},
      {role:'assistant',content:((t.edit?tr('预览修改')+'\n':'')+text+rows).slice(0,6000)}];
  });
}
export type Conversation={id:string;updated:number;turns:Turn[]};
export type Summary={id:string;updated:number;title:string};
const summary=(c:Conversation):Summary=>({id:c.id,updated:c.updated,title:c.turns[0]?.question.slice(0,180) ?? ''});

async function historyStore<T>(mode:IDBTransactionMode,run:(tx:IDBTransaction)=>()=>T):Promise<T>{
  const db=await new Promise<IDBDatabase>((resolve,reject)=>{
    const request=indexedDB.open(scoped('miles-write-assistant-history'),2);
    request.onupgradeneeded=event=>{
      const db=request.result;
      const conversations=event.oldVersion?request.transaction!.objectStore('conversations'):db.createObjectStore('conversations',{keyPath:'id'});
      db.createObjectStore('turns');
      const index=db.createObjectStore('summaries',{keyPath:'id'});
      index.createIndex('recent',['updated','id']);
      const cursor=conversations.openCursor();
      cursor.onsuccess=()=>{if(cursor.result){index.put(summary(cursor.result.value));cursor.result.continue();}};
    };
    request.onsuccess=()=>resolve(request.result);
    request.onerror=()=>reject(request.error);
  });
  try{
    return await new Promise<T>((resolve,reject)=>{
      const tx=db.transaction(['conversations','summaries','turns'],mode);
      tx.onabort=()=>reject(tx.error ?? Error(tr("对话记录操作失败")));
      const result=run(tx);
      tx.oncomplete=()=>resolve(result());
    });
  }finally{db.close();}
}

export function loadConversations(before?:Summary){
  return historyStore('readonly',tx=>{
    const page:Summary[]=[];
    const range=before?IDBKeyRange.upperBound([before.updated,before.id],true):undefined;
    const cursor=tx.objectStore('summaries').index('recent').openCursor(range,'prev');
    cursor.onsuccess=()=>{
      if(!cursor.result)return;
      page.push(cursor.result.value);
      if(page.length<=20)cursor.result.continue();
    };
    return ()=>({rows:page.slice(0,20),more:page.length>20});
  });
}

const turnRange=(id:string)=>IDBKeyRange.bound([id],[id,[]],false,true);

export function loadConversation(id:string){
  return historyStore('readonly',tx=>{
    // Original conversations remain readable. New turns are appended individually.
    const legacy=tx.objectStore('conversations').get(id);
    const meta=tx.objectStore('summaries').get(id);
    const turns=tx.objectStore('turns').getAll(turnRange(id));
    return ()=>meta.result?{id,updated:meta.result.updated,turns:[...legacy.result?.turns??[],...turns.result]} as Conversation:undefined;
  });
}

export function saveTurn(id:string,turn:Turn){
  return historyStore('readwrite',tx=>{
    const store=tx.objectStore('summaries'),request=store.get(id);
    request.onsuccess=()=>{
      const next=(request.result?.count ?? 0)+1;
      tx.objectStore('turns').add(turn,[id,next]);
      store.put({id,updated:Date.now(),title:request.result?.title ?? turn.question.slice(0,180),count:next});
    };
    return ()=>undefined;
  });
}
export function deleteConversation(id:string){
  return historyStore('readwrite',tx=>{
    tx.objectStore('turns').delete(turnRange(id));
    tx.objectStore('conversations').delete(id);tx.objectStore('summaries').delete(id);
    return ()=>undefined;
  });
}
