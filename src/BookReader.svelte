<script lang="ts">
  import {onMount,tick} from 'svelte';
  import type {DocumentItem,BookNote} from './documents';
  import {fileBytes} from './local-media';
  import {tr} from './i18n';

  let {doc,update,close}:{doc:DocumentItem;update:(doc:DocumentItem,notes:BookNote[])=>boolean;close:()=>void}=$props();
  let dialog:HTMLDialogElement,sheet:HTMLElement;
  let book=$state.raw<Awaited<ReturnType<typeof import('./epub').openBook>>>();
  let page=$state(0),query=$state(''),showNote=$state(false),draft=$state(''),error=$state('');
  const pages=$derived([{text:'',image:''},...(book?.pages??[])]);
  const current=$derived(pages[page]);
  const note=$derived(doc.notes?.find(n=>n.page===page)?.text??'');
  const term=$derived(query.trim().toLowerCase());
  const searchText=$derived(pages.map(p=>p.text.toLowerCase()));
  const results=$derived(term?searchText.flatMap((text,i)=>text.includes(term)?[i]:[]):[]);
  const parts=$derived(term?current.text.split(new RegExp('('+term.replace(/[.*+?^${}()|[\]\\]/g,'\\$&')+')','ig')):[current.text]);
  const illustration=$derived(page===0?Promise.resolve(doc.pages[0].image):current.image?book?.picture(current.image):undefined);
  let contact:{id:number;x:number;y:number}|undefined;
  onMount(()=>{
    dialog.showModal();
    dialog.focus();
    void import('./epub').then(({openBook})=>openBook(fileBytes(doc.original!))).then(b=>book=b)
      .catch(e=>error=e.message || tr('无法读取 EPUB，请选择未加密的完整书籍'));
  });
  function save(){
    if(!showNote || draft===note)return true;
    const notes=(doc.notes??[]).filter(n=>n.page!==page);
    if(draft.trim())notes.push({page,text:draft});
    if(notes.length>10000 || !update(doc,notes)){
      error=tr('笔记未能保存，请复制内容后重新打开书籍');return false;
    }
    error='';return true;
  }
  function protectDraft(e:BeforeUnloadEvent){
    if(showNote && draft!==note){e.preventDefault();e.returnValue='';}
  }
  function dismiss(){
    if(save() || (error && confirm(tr('放弃未保存的笔记并关闭？'))))close();
  }
  function go(index:number){
    if(index<0 || index>=pages.length || !save())return false;
    page=index;showNote=false;sheet.scrollTop=0;
    void tick().then(()=>sheet?.querySelector('mark')?.scrollIntoView({block:'center'}));return true;
  }
  function find(forward:boolean){
    if(!results.length)return;
    const hit=forward?results.find(i=>i>page):[...results].reverse().find(i=>i<page);
    go(hit??(forward?results[0]:results[results.length-1]));
  }
  function keyboard(e:KeyboardEvent){
    if(e.target instanceof HTMLSelectElement || e.target instanceof HTMLInputElement || e.target instanceof HTMLTextAreaElement)return;
    if(e.key==='ArrowRight')go(page+1);
    if(e.key==='ArrowLeft')go(page-1);
  }
  function swipe(e:PointerEvent){
    if(contact?.id!==e.pointerId)return;
    const dx=e.clientX-contact.x,dy=e.clientY-contact.y;
    contact=undefined;
    if(Math.abs(dx)>50 && Math.abs(dx)>Math.abs(dy)*1.5)go(page+(dx<0?1:-1));
  }
</script>

<svelte:window onbeforeunload={protectDraft}/>
<dialog class="book-reader" bind:this={dialog} aria-label={doc.name} oncancel={e=>{e.preventDefault();dismiss();}} onkeydown={keyboard}>
  <header>
    <strong title={doc.name}>{book?.title || doc.name}</strong>
    <button aria-label={tr('关闭书籍')} onclick={dismiss}>×</button>
  </header>
  <form onsubmit={e=>{e.preventDefault();find(true);}}>
    <input type="search" bind:value={query} placeholder={tr('在书中搜索')} aria-label={tr('在书中搜索')} maxlength="128" disabled={!book}/>
    {#if term}
      <small aria-live="polite">{tr('{0} 页匹配',results.length)}</small>
      <button type="button" disabled={!results.length} aria-label={tr('上一个结果')} onclick={()=>find(false)}>↑</button>
      <button disabled={!results.length} aria-label={tr('下一个结果')}>↓</button>
    {/if}
  </form>
  {#if error}<p role="alert">{error}</p>{/if}
  <article bind:this={sheet} onpointerdown={e=>{
    if(e.pointerType!=='mouse' && e.isPrimary){contact={id:e.pointerId,x:e.clientX,y:e.clientY};sheet.setPointerCapture(e.pointerId);}
  }} onpointerup={swipe} onpointercancel={()=>contact=undefined}>
    {#if illustration}
      {#await illustration then src}
        {#if src}<img {src} alt={page?current.text:doc.name} draggable="false"/>{/if}
      {:catch}<p>{tr('插图无法读取')}</p>{/await}
    {/if}
    {#each parts as text,i}{#if i%2}<mark>{text}</mark>{:else}{text}{/if}{/each}
  </article>
  {#if showNote}
    <textarea bind:value={draft} maxlength="4000" aria-label={tr('本页笔记')} placeholder={tr('本页笔记')}></textarea>
  {/if}
  <footer>
    <button onclick={()=>go(page-1)} disabled={!page} aria-label={tr('上一页')}>‹</button>
    <span aria-live="polite">{book?(page?page+' / '+(pages.length-1):tr('封面')):tr('正在打开书籍')}</span>
    <button onclick={()=>go(page+1)} disabled={page===pages.length-1} aria-label={tr('下一页')}>›</button>
    {#if doc.notes?.length}
      <select disabled={!book} aria-label={tr('笔记列表')} onchange={e=>{if(go(+e.currentTarget.value)){draft=note;showNote=true;}e.currentTarget.value='';}}>
        <option disabled selected value="">{tr('笔记列表')}</option>
        {#each [...doc.notes].sort((a,b)=>a.page-b.page) as n}
          <option value={n.page}>{n.page || tr('封面')} · {n.text.slice(0,20)}</option>
        {/each}
      </select>
    {/if}
    <button class="take" disabled={!book} onclick={()=>{
      if(showNote){if(save())showNote=false;}
      else{draft=note;showNote=true;void tick().then(()=>dialog.querySelector('textarea')?.focus());}
    }}>{showNote?tr('保存笔记'):note?tr('查看笔记'):tr('写笔记')}</button>
  </footer>
</dialog>

<style>
  dialog{position:fixed;margin:auto;padding:12px 18px;border:1px solid #ffffff98;border-radius:26px;background:#faf9f5;color:#252d36;width:min(700px,96vw);height:min(900px,94dvh);max-width:100vw;max-height:100dvh;box-shadow:0 16px 70px #14213633;overscroll-behavior:contain}
  dialog[open]{display:flex;flex-direction:column;gap:6px}
  dialog::backdrop{background:#17243557}
  form,header,footer{display:flex;align-items:center;gap:4px;flex:none}
  header{justify-content:space-between}
  strong{white-space:nowrap;overflow:hidden;text-overflow:ellipsis;font-size:16px}
  input,textarea,select{font:inherit;color:inherit;background:#eaece9;border:0;border-radius:14px;min-width:0;padding:8px 12px;height:42px}
  input{flex:1}
  textarea{height:clamp(64px,16dvh,150px);resize:none;background:#fff2cb}
  select{font-size:13px;max-width:120px;margin-left:auto}
  article{flex:1;overflow:auto;white-space:pre-line;font:19px/1.85 Georgia,'Songti SC',serif;letter-spacing:.01em;overflow-wrap:anywhere;overscroll-behavior:contain;touch-action:pan-y pinch-zoom;user-select:text;padding:8px 12px}
  img{display:block;width:100%;height:100%;object-fit:contain}
  mark{background:#ffda76}
  span,small{font-size:13px;white-space:nowrap;font-variant-numeric:tabular-nums}
  button{font-size:24px}
  .take{padding:0 14px;margin-left:auto;background:#274e55;color:white;white-space:nowrap;font-size:14px}
  p{margin:0;font-size:14px;color:#963413}
  @media(max-width:540px){dialog{padding:8px}article{font-size:17px}select{padding:4px}.take{padding:0 8px}footer{gap:0}}
</style>
