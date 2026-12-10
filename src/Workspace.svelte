<script lang="ts">
  import { onMount } from 'svelte';
  import App from './App.svelte';
  import { createBoard, listBoards, openBoards } from './storage';
  import type { DocumentItem } from './documents';

  const log=location.pathname.endsWith('/changes.html');
  const activeKey='miles-write-active-board';
  let board=$state(1), boards=$state<number[]>([1]), ready=$state(log), initialDoc=$state('');
  let catalog:IDBDatabase|undefined, channel:BroadcastChannel|undefined;
  async function refresh(){
    if(catalog)boards=await listBoards(catalog);
  }
  function select(id:number,doc=''){
    initialDoc=doc;board=id;
    try{localStorage.setItem(activeKey,String(id));}catch{}
  }
  async function create(doc:DocumentItem){
    if(!catalog)throw Error('无法保存新画板，请检查浏览器存储空间');
    const id=await createBoard(catalog,doc);
    boards=[...new Set([...boards,id])].sort((a,b)=>a-b);
    channel?.postMessage('created');
    select(id,doc.id);
  }
  onMount(()=>{
    if(log)return;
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
      ready=true;
    })();
    return ()=>{gone=true;window.removeEventListener('focus',update);channel?.close();catalog?.close();};
  });
</script>
{#if ready}
  {#key board}<App {board} {boards} {initialDoc} selectBoard={select} createBoard={create}/>{/key}
{/if}
