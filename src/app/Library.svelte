<script lang="ts">
  import {appName} from '../../shared/routes';
  import {tick} from 'svelte';
  import {tr} from '../locales/i18n';
  import Icon from '../components/Icon.svelte';
  import type {Hit,LocalSearch,Status} from '../search/types';

  let {boards,titles,recovery,create,open,settings,search,status,sync,notes,notesBusy,notesStatus,forgetNotes}:{
    boards:number[];titles:Record<number,string>;recovery:number[];
    create:()=>Promise<void>;open:(id:number,hit?:Hit)=>void;
    notes?:()=>void;notesBusy:boolean;notesStatus:string;forgetNotes?:()=>void;
    settings:(section?:string)=>void;search?:LocalSearch;status:Status;sync:string;
  }=$props();
  let query=$state(''),searching=$state(false),input=$state<HTMLInputElement>();
  let error=$state(''),creating=$state(false),limit=$state(40);
  const title=(id:number)=>titles[id] || tr('画板 ')+id;
  const results=$derived.by(()=>{
    if(!status.enabled || !query.trim())return [];
    return search?.find(query).filter(r=>boards.includes(r.board))??[];
  });
  const labels={title:tr('画板'),text:tr('文字'),ink:tr('手写'),file:tr('文件'),page:tr('文档正文')};
  function snippet(text:string){
    const i=text.toLowerCase().indexOf(query.trim().toLowerCase()),start=Math.max(0,i-24);
    return (start?'…':'')+text.slice(start,start+140)+(text.length>start+140?'…':'');
  }
  $effect(()=>{if(!status.enabled){query='';searching=false;}});
  async function showSearch(){
    if(!status.enabled){settings('search');return;}
    searching=true;await tick();input?.focus();
  }
  function key(e:KeyboardEvent){
    if(e.key==='Escape'){query='';searching=false;}
    if((e.metaKey || e.ctrlKey) && e.key.toLowerCase()==='k'){e.preventDefault();void showSearch();}
  }
  async function add(){
    if(creating)return;
    creating=true;
    try{await create();}catch(e){error=(e as Error).message;}finally{creating=false;}
  }
  const covers=[
    ['#36599c','#547ec0','M-8 96Q30 26 89 70T191 65T310 38M-8 101Q30 31 89 75T191 70T310 43'],
    ['#346d64','#569587','M22 160C116 -20 235 42 135 89S113 -9 261 37'],
    ['#a3432c','#cf7352','M-7 128 64 52 101 88 145 31 233 122 277 45M23 130 70 77 105 110 162 58 225 129'],
    ['#63528c','#8b79b0','M10 156Q199 -36 196 62C192 165 18 54 226 33'],
    ['#82582b','#bc8b45','M24 142Q144 10 114 64T179 62 251 36'],
    ['#365260','#5c8194','M-7 96C68 109 74 1 117 65S141 168 231 29'],
  ];
</script>
<svelte:window onkeydown={key}/>
<main class="library" aria-label={tr('个人主页')}>
  <div class="shelf">
    <header>
      <div class="brand"><img alt="" src="./nib.svg" width="32" height="32"/>{appName}</div>
      <div class="actions">
        <button type="button" class="find" aria-label={tr('搜索')} onclick={showSearch}><Icon name="search"/><span>{tr('搜索')}</span></button>
        <button type="button" aria-label={tr('设置')} onclick={()=>settings()}><Icon name="settings"/></button>
      </div>
    </header>
    <div class="heading">
      <div><h1>{tr('我的画板')}</h1>
        {#if sync}<p class="library-sync" role="status">{sync}</p>{/if}
      </div>
      <div class="commands">
      {#if notes}
        <button type="button" class="notes" disabled={notesBusy} onclick={notes} aria-describedby="note-info">
          <svg aria-hidden="true" width="19" height="19" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
            <path d="M4 10a8 8 0 0 1 14-3l2 2m0-5v5h-5M20 14a8 8 0 0 1-14 3l-2-2m0 5v-5h5"/>
          </svg>
          {tr('同步 Notability')}
        </button>
      {/if}
      <button type="button" class="new" disabled={creating} onclick={add}><Icon name="plus"/>{tr('新建画板')}</button>
      </div>
    </div>
    {#if notes}
      <div class="note-info" id="note-info">
        <span role="status">{notesStatus || tr('从 Google Drive 的 Notability 文件夹导入 PDF 和 .note 手写笔迹')}</span>
        {#if forgetNotes}<button type="button" disabled={notesBusy} onclick={forgetNotes}>{tr('断开连接')}</button>{/if}
      </div>
    {/if}
    {#if error}<p role="alert">{error}</p>{/if}
    {#if searching && status.enabled}
      <div class="query">
        <Icon name="search"/>
        <input type="search" bind:this={input} value={query} oninput={e=>{limit=40;query=e.currentTarget.value;}}
          aria-label={tr('搜索所有画板')} placeholder={tr('搜索手写、文字和文档')} maxlength="128"
          autocomplete="off" autocapitalize="off" spellcheck="false" translate="no"/>
        <button type="button" aria-label={tr('关闭搜索')} onclick={()=>{query='';searching=false;}}><Icon name="close"/></button>
      </div>
    {/if}
    {#if status.enabled && status.stage!=='ready'}
      <button class="loading" onclick={()=>settings('search')}>{status.note}
        {#if status.stage!=='failed'}<progress aria-label={tr('搜索')} max="100" value={status.stage==='load'?undefined:status.progress}></progress>{/if}
      </button>
    {/if}
    {#if status.enabled && query.trim()}
      <section class="matches" aria-label={tr('搜索结果')}>
        <p role="status">{results.length?tr('{0} 条结果',results.length):status.stage==='ready'?tr('没有找到匹配的内容'):tr('当前索引中暂无结果')}</p>
        {#each results.slice(0,limit) as hit}
          <button type="button" onclick={()=>open(hit.board,hit)}>
            <b>{title(hit.board)}</b>
            <span>{hit.approximate?tr('可能匹配')+' · ':''}{labels[hit.kind]}{hit.page?' · '+tr('第 {0} 页',hit.page):''}</span>
            {#if hit.kind!=='title'}<span class="excerpt">{snippet(hit.text)}</span>{/if}
          </button>
        {/each}
        {#if results.length>limit}<button onclick={()=>limit+=40}>{tr('显示更多')}</button>{/if}
      </section>
    {:else}
      <div class="books">
        {#each boards as id (id)}
          {@const cover=covers[(id-1)%covers.length]}
          <button class="book" type="button" onclick={()=>open(id)} data-board={id} aria-label={title(id)}>
            <span class="cover" style:--edge={cover[0]} style:--face={cover[1]} aria-hidden="true">
              <svg viewBox="0 0 260 154" preserveAspectRatio="none"><path d={cover[2]}/></svg>
              <span class="folio">{String(id).padStart(2,'0')}</span>
              <span class="band"></span>
            </span>
            <b>{title(id)}</b>
            {#if recovery.includes(id)}<small>{tr('恢复副本')}</small>{/if}
          </button>
        {/each}
        <button type="button" class="book blank" onclick={add} disabled={creating}>
          <span class="outline"><Icon name="plus"/></span><b>{tr('空白画板')}</b>
        </button>
      </div>
    {/if}
  </div>
</main>

<style>
  main.library{--ink:#172437;--muted:#54647b;--line:#ced7e1;--surface:#fff;--blue:#185fc4;background:#f6f7fa;color:var(--ink);overflow:auto;overscroll-behavior:contain;font-family:"SF Pro Text","PingFang SC","PingFang TC","Helvetica Neue",sans-serif}
  :global(:root.dark) main.library{--ink:#edf3ff;--muted:#afbed3;--surface:#2a313b;--line:#485263;--blue:#9cc6ff;background:#1c2128}
  .shelf{width:min(1080px,100%);margin:auto;padding:max(26px,env(safe-area-inset-top)) max(30px,env(safe-area-inset-right)) max(60px,env(safe-area-inset-bottom)) max(30px,env(safe-area-inset-left))}
  header,.heading,.brand,.actions,button,.query{display:flex;align-items:center}
  header,.heading{justify-content:space-between;gap:12px}
  .brand{gap:9px;font-weight:650;letter-spacing:-.04em;font-size:21px}
  .brand img{border-radius:9px;box-shadow:0 1px 3px #29354326}
  button{height:auto;justify-items:start;font:inherit;color:inherit;border:0;background:none;cursor:pointer;justify-content:center;min-height:44px;min-width:44px;gap:7px;padding:0;touch-action:manipulation}
  button:focus-visible,input:focus-visible{outline:3px solid var(--blue);outline-offset:4px}
  .actions{gap:10px}
  .actions button,.new,.notes,.query{background:var(--surface);border-radius:24px;box-shadow:0 1px 4px #1e355514,inset 0 0 0 1px #8192ab21;font-weight:560;font-size:15px}
  .find{padding-inline:17px}
  .library :global(.icon){width:21px;height:21px;flex:none}
  .heading{margin:clamp(40px,8vh,88px) 0 28px}
  h1{font:680 clamp(29px,4vw,42px)/1.16 "SF Pro Display","PingFang SC","PingFang TC","Helvetica Neue",sans-serif;letter-spacing:-.04em;margin:0}
  .new{background:#155fc5;color:white;padding:0 20px;flex:none}
  .commands,.note-info{display:flex;align-items:center;gap:10px;flex-wrap:wrap}
  .notes{padding:0 16px;color:var(--blue)}
  .notes:disabled{opacity:.65;cursor:progress}
  .note-info{margin:-14px 0 24px;font-size:14px;line-height:1.5;color:var(--muted);overflow-wrap:anywhere}
  .note-info button{color:var(--blue);font-size:inherit}
  @media(max-width:720px){.heading{flex-wrap:wrap}.commands{width:100%}.commands button{flex:1 0 auto}}
  .library-sync{color:var(--muted);font-size:14px;margin:9px 0 0;line-height:1.45}
  .books{display:grid;grid-template-columns:repeat(auto-fill,minmax(204px,1fr));gap:36px 26px}
  .book{display:grid;grid-template-columns:minmax(0,1fr);justify-items:stretch;text-align:left;justify-content:stretch;align-content:start;gap:13px;min-width:0;border-radius:10px}
  .book b{font-size:16px;font-weight:550;max-width:100%;white-space:nowrap;text-overflow:ellipsis;overflow:hidden;padding-left:3px}
  .book small{color:var(--muted)}
  .cover,.outline{aspect-ratio:1.46;position:relative;border-radius:6px 13px 13px 6px;display:block;width:100%;overflow:hidden}
  .cover{background:linear-gradient(90deg,#0002,#fff2 1.8%,transparent 4%,#0002 6%,#fff2 6.6%,transparent 8%),linear-gradient(140deg,var(--face),var(--edge));box-shadow:0 2px 0 #fff,0 3px 0 #bac2ce,0 5px 0 var(--edge),0 9px 14px -6px #162e4c55}
  .cover svg{position:absolute;inset:0;width:100%;height:100%;stroke:#ffffff5e;stroke-width:1.4;fill:none}
  .band{position:absolute;right:9%;height:100%;width:4%;background:linear-gradient(90deg,#0003,#fff1 20%,#0001 85%,#0004),var(--edge);box-shadow:1px 0 3px #13244340}
  .folio{position:absolute;left:13%;top:12%;font:italic 26px Georgia,serif;color:white}
  .outline{display:grid;place-items:center;border:1.5px dashed var(--line);color:var(--blue);background:radial-gradient(var(--line) .8px,transparent 1px) 0 0/15px 15px}
  .outline :global(.icon){width:38px;height:38px;border-radius:50%;background:var(--surface);padding:7px}
  .blank{color:var(--muted)}
  .loading{display:flex;gap:12px;flex-wrap:wrap;justify-content:flex-start;font-size:14px;color:var(--muted);margin:0 0 20px}
  progress{accent-color:var(--blue);max-width:150px}
  .query{margin-bottom:24px;gap:12px;padding:4px 6px 4px 19px;color:var(--muted)}
  .query input::-webkit-search-cancel-button{display:none}
  .query input{min-width:0;width:100%;font:inherit;font-size:17px;color:var(--ink);border:0;background:none;outline:none;height:40px}
  .query:focus-within{box-shadow:0 0 0 2px var(--blue)}
  .matches button{width:100%;text-align:left;display:grid;border-radius:0;grid-template-columns:minmax(0,1fr) auto;gap:7px 18px;border-top:1px solid var(--line);padding:20px 3px;overflow-wrap:anywhere}
  .matches p,.matches span{font-size:14px;color:var(--muted)}
  .matches .excerpt{font-size:16px;grid-column:1/-1;color:var(--ink)}
  @media(hover:hover){button:hover{color:var(--blue)}button.new:not(:disabled):hover{color:white;background:#114eaa}}
  @media(prefers-reduced-motion:no-preference) and (hover:hover){.cover,.outline{transition:transform .2s}.book:hover :is(.cover,.outline){transform:translateY(-4px)}}
  @media(max-width:570px){
    .shelf{padding-inline:max(18px,env(safe-area-inset-left)) max(18px,env(safe-area-inset-right))}
    .books{grid-template-columns:repeat(2,minmax(0,1fr));gap:27px 16px}
    .new{padding-inline:13px;font-size:14px}.find{padding:0}.find span{display:none}
    .brand{font-size:18px}.book b{font-size:15px}.folio{font-size:20px}
    .heading{margin:36px 0 22px}h1{font-size:26px}
  }
</style>
