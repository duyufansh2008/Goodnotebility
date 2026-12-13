import { api } from '../app/access';
import type { Item } from '../ink/ink';
import { openNotebook, readNotebook, saveChange } from '../storage/storage';
import {journalLayout} from '../../shared/journal-layout';
import { releaseNotes } from '../../shared/releases';
type Change=[string,Item|null];
type Row=[string,Item|null,number];
export class SharedJournal {
  private rev=0;
  private rows=new Map<string,Item>();
  private versions=new Map<string,number>();
  async read(){
    const data=await api<{rev:number;changes:Row[]}>('journal?since='+this.rev);
    const cache:Change[]=[];
    for(const [id,item,rev] of data.changes){
      if(rev<(this.versions.get(id) || 0))continue;
      cache.push([id,item]);
      if(this.versions.get(id)===rev)continue;
      this.versions.set(id,rev);
      if(item)this.rows.set(id,item);else this.rows.delete(id);
    }
    this.rev=Math.max(data.rev,this.rev);
    if(cache.length)try{
      const db=await openNotebook('shared');
      try{await saveChange(db,cache);}finally{db.close();}
    }catch{/* The online journal remains available when local storage is full. */}
    return [...this.rows.values()];
  }
  async write(batch:Change[],legacy=false){
    const changes=batch.map(([id,item])=>[id,item,this.versions.get(id) || 0]);
    const ack=await api<{versions:[string,number][]}>('journal','PATCH',{changes,legacy});
    if(!legacy)for(const [i,[id,rev]] of ack.versions.entries()){
      if(rev<(this.versions.get(id) || 0))continue;
      this.versions.set(id,rev);
      const item=batch[i][1];if(item)this.rows.set(id,item);else this.rows.delete(id);
    }
  }
  async importLegacy(){
    const marker='miles-write-journal-imported-v1';
    if(localStorage.getItem(marker))return;
    const db=await openNotebook(true);
    try{
      const rows=await readNotebook(db);
      const published=await new Promise<IDBValidKey[]>((resolve,reject)=>{
        const q=db.transaction('published').objectStore('published').getAllKeys();
        q.onsuccess=()=>resolve(q.result);q.onerror=()=>reject(q.error);
      });
      const relocate=journalLayout(rows);
      const defaults=new Map(releaseNotes(true).map(s=>[s.id,s]));
      const ids=new Set(rows.map(s=>s.id));
      const edits:Change[]=[];
      for(const item of rows){
        const seed=defaults.get(item.id);
        // Older printed text was positioned by measuring the local system font.
        if(seed && item.tool==='text' && !item.rotation && seed.text===item.text && seed.size===item.size && seed.color===item.color && seed.width===item.width && seed.x===item.x)continue;
        edits.push([item.id,relocate(item)]);
      }
      for(const id of published)if(typeof id==='string' && !ids.has(id))edits.push([id,null]);
      if(edits.length)await this.write(edits,true);
      localStorage.setItem(marker,'1');
    }finally{db.close();}
  }
}
