<script lang="ts">
  import {onMount,tick} from 'svelte';
  import type {DocumentItem,BookNote} from './documents';
  import type {Camera,Stroke} from '../ink/ink';
  import {fileBytes} from './local-media';
  import {tr} from '../locales/i18n';
  import {glass} from '../components/glass';
  import Icon from '../components/Icon.svelte';
  import BookLeaf from './BookLeaf.svelte';
  import {spreadFrame,pageAt,paintAnnotations} from './book-spread';

  let {doc,camera,ink,update,close,start,remember}:{doc:DocumentItem;camera:Camera;ink:Stroke[];
    update:(doc:DocumentItem,notes:BookNote[])=>boolean;close:()=>void;start:number;remember:(page:number)=>void}=$props();
  let book=$state.raw<Awaited<ReturnType<typeof import('./epub').openBook>>>();
  let page=$state(1),query=$state(''),panel=$state<'notes'|'search'|''>(''),draft=$state(''),error=$state('');
  let width=$state(window.innerWidth),height=$state(window.innerHeight);
  let controls:HTMLDivElement,spread=$state<HTMLDivElement>(),overlay=$state<HTMLCanvasElement>();
  let baseNote=$state(''),coverNote=$state(false);
  const notePage=$derived(coverNote?0:page);
  const count=$derived(book?.pages.length??0);
  const left=$derived(page%2?page:page-1);
  const frame=$derived(spreadFrame(doc));
  const box=$derived(frame.box);
  const x=$derived((box.x-camera.x)*camera.zoom),y=$derived((box.y-camera.y)*camera.zoom);
  const right=$derived((box.right-camera.x)*camera.zoom),bottom=$derived((box.bottom-camera.y)*camera.zoom);
  const visible=$derived(right>0 && bottom>0 && x<width && y<height);
  const term=$derived(query.trim().toLowerCase());
  const searchText=$derived(book?.pages.map(p=>p.text.toLowerCase())??[]);
  const results=$derived(term?searchText.flatMap((text,i)=>text.includes(term)?[i+1]:[]):[]);
  const annotations=$derived(ink.filter(s=>s.book?.id===doc.id && (s.book.page===left || s.book.page===left+1)));
  const ratio=$derived(frame.scale*camera.zoom*devicePixelRatio>1.25?2:1);
  const top=$derived(Math.max(12,Math.min(height-(width<600?128:76),bottom+14)));
  const barWidth=$derived(Math.min(338,width-16));
  const barX=$derived(Math.max(8,Math.min(width-barWidth-(width>450?84:8),(x+right-barWidth)/2)));
  $effect(()=>{if(overlay)paintAnnotations(overlay,annotations,ratio);});
  onMount(()=>{
    void import('./epub').then(({openBook})=>openBook(fileBytes(doc.original!))).then(b=>{
      book=b;page=Math.max(1,Math.min(start,b.pages.length));
      if(!b.pages.length)error=tr('书中没有可显示的正文');
    }).catch(e=>error=e.message || tr('无法读取 EPUB，请选择未加密的完整书籍'));
  });

  export function currentPage(){return left;}
  export function capture(){
    if(!spread || !book)return;
    const view=spread,source=doc,first=left;
    return {doc:source,scale:frame.scale,render:async()=>{
      const {default:render}=await import('html2canvas');
      if(!view.isConnected || source!==doc || first!==left)throw Error(tr('书页已改变，请重新提问'));
      // Capture the two leaves and their ink in page coordinates. The snapshot
      // applies the board camera, rotation and scale exactly once.
      return render(view,{scale:1.5,logging:false,backgroundColor:'#fffefa',removeContainer:true,
        onclone:(_root,element)=>{
          element.style.transform='none';element.style.left='0';element.style.top='0';
        },
        ignoreElements:node=>!node.contains(view) && !view.contains(node) && !['HEAD','LINK','STYLE','META'].includes(node.tagName)
      });
    }};
  }
  function readNote(index:number){return doc.notes?.find(n=>n.page===index)?.text??'';}
  export function save(){
    if(panel!=='notes' || draft===baseNote)return true;
    const notes=(doc.notes??[]).filter(n=>n.page!==notePage);
    if(draft.trim())notes.push({page:notePage,text:draft});
    if(readNote(notePage)!==baseNote || notes.length>10000 || !update(doc,notes)){
      error=tr('笔记未能保存，请复制内容后重新打开书籍');return false;
    }
    baseNote=draft;error='';return true;
  }
  function dismiss(){
    if(save() || confirm(tr('放弃未保存的笔记并关闭？')))close();
  }
  function protectDraft(e:BeforeUnloadEvent){
    if(panel==='notes' && draft!==baseNote){e.preventDefault();e.returnValue='';}
  }
  export function go(index:number){
    if(index<1 || index>count || !Number.isInteger(index) || !save())return;
    coverNote=false;page=index;remember(page);
    if(panel==='notes')baseNote=draft=readNote(page);
  }
  function visitNote(index:number){
    if(index>0){go(index);return;}
    if(!save())return;
    coverNote=true;baseNote=draft=readNote(0);
  }
  export function turn(step:number){go(left+step*2);}
  export function anchor(point:{x:number;y:number}){return pageAt(doc,point,left,count);}
  function find(forward:boolean){
    if(!results.length)return;
    const hit=forward?results.find(i=>i>page):[...results].reverse().find(i=>i<page);
    go(hit??(forward?results[0]:results[results.length-1]));
  }
  function toggle(next:'notes'|'search'){
    if(!save())return;
    coverNote=false;panel=next===panel?'':next;
    if(panel==='notes')baseNote=draft=readNote(page);
    if(panel!=='search')query='';
    void tick().then(()=>controls?.querySelector<HTMLElement>('textarea,input[type=search]')?.focus({preventScroll:true}));
  }
  function keyboard(e:KeyboardEvent){
    if(!(e.target instanceof Node) || !controls.contains(e.target))return;
    if(e.target instanceof HTMLSelectElement || e.target instanceof HTMLInputElement || e.target instanceof HTMLTextAreaElement)return;
    if(e.key==='ArrowRight')turn(1);
    if(e.key==='ArrowLeft')turn(-1);
    if(e.key==='Escape')dismiss();
  }
</script>

<svelte:window bind:innerWidth={width} bind:innerHeight={height} onbeforeunload={protectDraft} onkeydown={keyboard}/>
{#if visible}
  <div class="book-spread" bind:this={spread} aria-label={doc.name} role="group"
    style:left={(doc.x-camera.x)*camera.zoom+'px'} style:top={(doc.y-camera.y)*camera.zoom+'px'}
    style:transform={'rotate('+frame.rotation+'rad) scale('+frame.scale*camera.zoom+')'}>
    {#if book}
      {#each [left,left+1] as index (index)}
        <BookLeaf page={book.pages[index-1]} {index} {term} picture={book.picture}
          title={book.title || doc.name} noted={!!readNote(index)}/>
      {/each}
      <canvas class="book-ink" bind:this={overlay} aria-hidden="true"></canvas>
    {:else}
      <div class="opening">{error || tr('正在打开书籍')}</div>
    {/if}
  </div>
{/if}
<div class="book-reader" role="group" aria-label={doc.name} bind:this={controls}
  style:display={visible || panel || error?null:'none'} style:top={top+'px'} style:left={barX+'px'} style:width={barWidth+'px'}>
  <div class="book-tools material" use:glass>
    <button disabled={left===1} aria-label={tr('上一页')} onclick={()=>turn(-1)}><Icon name="back"/></button>
    <label class="page-count">
      <input type="number" aria-label={tr('跳到书页')} min="1" max={count} value={page} disabled={!count}
        onkeydown={e=>{if(e.key==='Enter')e.currentTarget.blur();}}
        onchange={e=>{go(+e.currentTarget.value);e.currentTarget.value=String(page);}}/>
      <span aria-live="polite">/ {count}</span>
    </label>
    <button class="next" disabled={left+1>=count} aria-label={tr('下一页')} onclick={()=>turn(1)}><Icon name="back"/></button>
    <button disabled={!count} aria-label={tr('在书中搜索')} aria-pressed={panel==='search'} onclick={()=>toggle('search')}><Icon name="search"/></button>
    <button disabled={!count} aria-label={readNote(page)?tr('查看笔记'):tr('写笔记')} aria-pressed={panel==='notes'} onclick={()=>toggle('notes')}><Icon name="pencil"/></button>
    <button aria-label={tr('关闭书籍')} onclick={dismiss}><Icon name="close"/></button>
  </div>
  <div class="book-extra material" class:above={top>height/2} hidden={!panel && !error}>
    {#if error}<p role="alert">{error}</p>{/if}
    {#if panel==='search'}
      <form onsubmit={e=>{e.preventDefault();find(true);}}>
        <input type="search" bind:value={query} placeholder={tr('在书中搜索')} aria-label={tr('在书中搜索')} maxlength="128"/>
        {#if term}<small aria-live="polite">{tr('{0} 页匹配',results.length)}</small>{/if}
        <button type="button" disabled={!results.length} aria-label={tr('上一个结果')} onclick={()=>find(false)}>↑</button>
        <button disabled={!results.length} aria-label={tr('下一个结果')}>↓</button>
      </form>
    {:else if panel==='notes'}
      <div class="note-tools">
        {#each [left,left+1] as i}
          {#if i<=count}<button aria-pressed={i===notePage} onclick={()=>go(i)}>{i}</button>{/if}
        {/each}
        <select aria-label={tr('笔记列表')} onchange={e=>{visitNote(+e.currentTarget.value);e.currentTarget.value='';}}>
          <option disabled selected value="">{coverNote?tr('封面'):tr('笔记列表')}</option>
          {#each [...doc.notes??[]].sort((a,b)=>a.page-b.page) as n}
            <option value={n.page}>{n.page || tr('封面')} · {n.text.slice(0,20)}</option>
          {/each}
        </select>
        <button class="save" onclick={()=>toggle('notes')}>{tr('保存笔记')}</button>
      </div>
      <textarea bind:value={draft} maxlength="4000" aria-label={tr('本页笔记')} placeholder={tr('本页笔记')}></textarea>
    {/if}
  </div>
</div>

<style>
  .book-spread{display:flex;position:absolute;transform-origin:0 0;pointer-events:none;user-select:none;-webkit-user-select:none;border-radius:8px;background:#fffef9;box-shadow:0 2px #c6c1b5,0 5px #fdfbf4,0 7px #beb9ad,0 9px #f4f1e9,0 11px #b6b1a5,0 18px 32px #29271f29,0 2px 18px #25292f20}
  .book-ink{position:absolute;inset:0;width:100%;height:100%;mix-blend-mode:multiply}
  .opening{display:grid;place-items:center;width:1280px;height:896px;font-size:24px;color:#726b60}
  .book-reader{position:absolute;z-index:2;user-select:none;color:#2e3745}
  .book-tools,.note-tools,form{display:flex;align-items:center;justify-content:space-between}
  .book-tools{padding:3px 5px;background:#fffffff2}
  button{width:40px;min-width:36px;height:40px;flex-shrink:0}
  button[aria-pressed=true]{background:#dceafa;color:#195db3}
  .next :global(svg){rotate:180deg}
  .page-count{display:flex;align-items:center;white-space:nowrap;font-size:14px;font-variant-numeric:tabular-nums;min-width:0}
  .page-count input{appearance:textfield;text-align:center;border:none;width:48px;min-width:30px;font-weight:600;background:#67738a12;padding:6px 2px;border-radius:9px;color:inherit}
  input::-webkit-inner-spin-button{appearance:none}
  .page-count span{color:#535e6c;padding-left:4px;font-size:13px}
  .book-extra[hidden]{display:none}
  .book-extra{padding:8px;position:absolute;top:calc(100% + 8px);left:0;right:0;background:#fffffff5;border-radius:19px}
  .above{top:auto;bottom:calc(100% + 8px)}
  input[type=search],textarea,select{font:inherit;font-size:14px;color:inherit;background:#e9edf2;border:0;border-radius:12px;min-width:0;flex:1;padding:8px 10px;height:38px}
  textarea{display:block;resize:none;width:100%;height:clamp(66px,15dvh,145px);margin-top:6px;background:#fff6d8}
  small{padding-left:6px;font-size:12px;white-space:nowrap}
  .save{padding:0 12px;width:auto;color:#18589d;font-weight:600;font-size:13px}
  p{margin:6px;font-size:14px;color:#963413}
</style>
