import {Converter} from 'opencc-js/t2cn';
import type {Hit,Row} from './types';

const simplify=Converter({from:'t',to:'cn'});
const normalize=(s:string)=>simplify(s.normalize('NFKC').toLowerCase().replace(/\s+/gu,''));
type Entry={row:Hit;terms:string[]};
function grams(s:string){
  const keys=new Set<string>();
  for(let i=0;i<s.length;i++){
    keys.add(s[i]);
    if(i)keys.add(s.slice(i-1,i+1));
  }
  return keys;
}
function near(term:string,q:string){
  // One substituted character, restricted to nontrivial queries.
  const half=q.length>>1;
  return [0,half].some(i=>{
    const part=i?q.slice(i):q.slice(0,half);
    for(let pos=term.indexOf(part);pos>=0;pos=term.indexOf(part,pos+1)){
      const start=pos-i;
      if(start<0 || start+q.length>term.length)continue;
      let misses=0;
      for(let j=0;j<q.length && misses<2;j++)if(q[j]!==term[start+j])misses++;
      if(misses<2)return true;
    }
    return false;
  });
}
export class SearchIndex{
  private postings=new Map<string,Set<Entry>>();
  private boards=new Map<number,Entry[]>();
  remove(id:number){
    for(const entry of this.boards.get(id)??[])for(const term of entry.terms)for(const key of grams(term)){
      const list=this.postings.get(key);
      if(list && list.delete(entry) && !list.size)this.postings.delete(key);
    }
    this.boards.delete(id);
  }
  replace(board:number,rows:Row[]){
    this.remove(board);
    const entries:Entry[]=[];
    for(const {alternatives,key,...row} of rows){
      if(!row.text)continue;
      const terms=[row.text,...alternatives??[]].map(normalize);
      const entry={row:{board,...row},terms};
      entries.push(entry);
      for(const term of terms)for(const key of grams(term)){
        let list=this.postings.get(key);
        if(!list){list=new Set();this.postings.set(key,list);}
        list.add(entry);
      }
    }
    this.boards.set(board,entries);
  }
  find(query:string){
    const q=normalize(query.trim().slice(0,128));
    if(!q)return [];
    const exact:Hit[]=[],similar:Hit[]=[];
    const candidates=new Set(this.postings.get(q.slice(0,2)));
    if(q.length>=3)for(const e of this.postings.get(q.slice(-2))??[])candidates.add(e);
    if(q.length===3)for(const e of this.postings.get(q[0])??[])candidates.add(e);
    for(const {row,terms} of candidates){
      if(terms[0].includes(q))exact.push(row);
      else if(terms.slice(1).some(t=>t.includes(q)) || q.length>=3 && near(terms[0],q))
        similar.push({...row,approximate:true});
    }
    return exact.concat(similar);
  }
}
