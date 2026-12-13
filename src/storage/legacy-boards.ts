import {activeSubject,scoped} from '../app/access';
import {addPersonal,request,readMeta,writeMeta} from './personal-store';
import {listBoards,openBoards,openNotebook,readNotebook} from './storage';

// The shared pre-login stores have no owner. Bind the copy once, only after explicit consent.
async function claimDB(){
  const r=indexedDB.open('miles-write-legacy-owner',1);
  r.onupgradeneeded=()=>r.result.createObjectStore('claim');return request(r);
}
async function owner(claim=false){
  const db=await claimDB();
  try{
    const tx=db.transaction('claim',claim?'readwrite':'readonly'),store=tx.objectStore('claim');
    const done=new Promise<void>((ok,fail)=>{tx.oncomplete=()=>ok();tx.onabort=()=>fail(tx.error);});
    let value=await request(store.get('owner'));
    if(claim && !value){value=activeSubject();store.put(value,'owner');}
    await done;return value;
  }finally{db.close();}
}
export async function legacyAvailable(personal:IDBDatabase){
  const bound=await owner();if((bound && bound!==activeSubject()) || await readMeta(personal,'legacyDone'))return false;
  const catalog=await openBoards(true),first=await openNotebook(false,1,true);
  try{return (await listBoards(catalog)).ids.length>1 || (await request(first.transaction('strokes').objectStore('strokes').count()))>0;}
  finally{catalog.close();first.close();}
}
export async function copyLegacy(personal:IDBDatabase){
  if(await owner(true)!==activeSubject())throw Error('这批旧画板已归入其他账户');
  const catalog=await openBoards(true);
  try{
    const {ids,titles}=await listBoards(catalog);let first=0;
    for(const id of ids){
      const db=await openNotebook(false,id,true);
      try{
        const items=await readNotebook(db,id);
        if(id===1 && !items.length && !titles[id])continue;
        const next=await addPersonal(personal,items,titles[id] || '','legacy:'+id);
        const view=localStorage.getItem('miles-write-view-v1'+(id===1?'':'-'+id));
        if(view)localStorage.setItem(scoped('miles-write-view-v1-'+next),view);
        first ||=next;
      }finally{db.close();}
    }
    await writeMeta(personal,'legacyDone',true);return first;
  }finally{catalog.close();}
}
