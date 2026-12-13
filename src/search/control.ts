import {scoped} from '../app/access';
import {tr} from '../locales/i18n';
import type {Item} from '../ink/ink';
import type {Engine} from './search-engine';
import type {LocalSearch,Model,Status} from './types';

export const off:Status={enabled:false,model:'small',stage:'off',progress:0,note:''};
export function localSearch(catalog:IDBDatabase,report:(value:Status)=>void){
  const key=scoped('miles-write-search'),db=scoped('miles-write-index');
  let engine:Engine|undefined,run=0,names=new Map<number,string>();
  function stop(){run++;engine?.dispose();engine=undefined;}
  async function load(value:string|null,clear=false){
    stop();
    const token=run;
    const model:Model=value==='medium'?'medium':'small';
    const enabled=value===model;
    report(enabled?{enabled,model,stage:'download',progress:0,note:tr('正在准备识别文件 · {0}%',0)}:off);
    if(clear){
      const deletion=indexedDB.deleteDatabase(db);
      const removed=await new Promise<boolean>((resolve,reject)=>{
        deletion.onsuccess=()=>resolve(true);deletion.onerror=()=>reject(deletion.error);
      }).catch(()=>{if(token===run)report({...off,enabled,model,stage:'failed',note:tr('无法清除索引')});return false;});
      if(!removed)return;
      if(!enabled && token===run)report({...off,note:tr('已清除本机搜索索引')});
    }
    if(!enabled || token!==run)return;
    try{
      const {Engine}=await import('./search-engine');
      if(token!==run)return;
      engine=new Engine(catalog,db,model,report);
      engine.boards(names);
      await engine.start();
    }catch{if(token===run)report({enabled,model,stage:'failed',note:tr('无法加载本机搜索，请重试'),progress:0});}
  }
  const changes=(e:StorageEvent)=>{if(e.key===key)void load(e.newValue);};
  window.addEventListener('storage',changes);
  void load(localStorage.getItem(key));
  const actions:LocalSearch={
    settings(enabled,model,clear=false){
      localStorage.setItem(key,enabled?model:'off');
      void load(enabled?model:null,clear);
    },
    find:q=>engine?.find(q)??[],
    recognize:s=>engine?.recognize(s)??Promise.reject(Error(tr('正在加载识别模型')))
  };
  return {actions,dispose(){stop();window.removeEventListener('storage',changes);},
    catalog(ids:number[],titles:Record<number,string>){
      names=new Map(ids.map(id=>[id,titles[id] || tr('画板 ')+id]));engine?.boards(names);
    },
    change:(id:number,batch?:[string,Item|null][])=>engine?.change(id,batch)};
}
