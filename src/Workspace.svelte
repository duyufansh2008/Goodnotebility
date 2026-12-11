<script lang="ts">
  import {tr} from './i18n';
  import { onMount } from 'svelte';
  import App from './App.svelte';
  import { createBoard, listBoards, openBoards, titleBoard } from './storage';
  import type { DocumentItem } from './documents';

  import type { Role } from './access';
  let {role,logout}:{role:Role;logout:()=>Promise<void>}=$props();
  const directJournal=location.pathname.endsWith('/changes.html');
  const activeKey='miles-write-active-board';
  let board=$state(1), boards=$state<number[]>([1]), ready=$state(false), initialDoc=$state('');
  let titles=$state<Record<number,string>>({});
  let catalog:IDBDatabase|undefined, channel:BroadcastChannel|undefined;
  async function refresh(){
    if(catalog){const list=await listBoards(catalog);boards=list.ids;titles=list.titles;}
  }
  async function renameBoard(id:number,title:string){
    if(!catalog || id<=0)return;
    await titleBoard(catalog,id,title);await refresh();channel?.postMessage('renamed');
  }
  function select(id:number,doc=''){
    initialDoc=doc;board=id;
    if(id>0)try{localStorage.setItem(activeKey,String(id));}catch{}
    const url=new URL(location.href);
    url.pathname=url.pathname.replace(/[^/]*$/,'')+(id===0?'changes.html':'');
    history.replaceState(null,'',url);
    document.title=tr(id===0?'画布更新记录 · Miles':'手写画布 · Miles');
  }
  async function create(doc?:DocumentItem){
    if(!catalog)throw Error(tr("无法保存新画板，请检查浏览器存储空间"));
    const id=await createBoard(catalog,doc);
    boards=[...new Set([...boards,id])].sort((a,b)=>a-b);
    channel?.postMessage('created');
    select(id,doc?.id);
  }
  onMount(()=>{

    let gone=false;
    const update=()=>{void refresh().catch(()=>{});};
    (async()=>{
      try{
        catalog=await openBoards();
        if(gone){catalog.close();return;}
        if('BroadcastChannel' in window){
          channel=new BroadcastChannel('miles-write-boards');channel.onmessage=update;
        }
        window.addEventListener('focus',update);
        await refresh();
        const last=Number(localStorage.getItem(activeKey));
        if(boards.includes(last))board=last;
      }catch{/* The original notebook remains usable if the board list cannot be opened. */}
      if(directJournal)board=0;
      ready=true;
    })();
    return ()=>{gone=true;window.removeEventListener('focus',update);channel?.close();catalog?.close();};
  });
</script>
{#if ready}
  {#key board}<App {titles} {renameBoard} {role} {logout} {board} {boards} {initialDoc} selectBoard={select} createBoard={create}/>{/key}
{/if}
