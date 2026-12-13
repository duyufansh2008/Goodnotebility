<script lang="ts">
  import {tr} from '../locales/i18n';
  import type { DocumentItem } from './documents';
  import Icon from '../components/Icon.svelte';
  import { glass } from '../components/glass';
  let {doc,index,jump}:{doc:DocumentItem;index:number;jump:(doc:DocumentItem,index:number)=>void}=$props();
  let expanded=$state(false),host:HTMLDivElement;
  let suppressClick=false;
  let drag:{id:number;y:number;start:number;upStep:number;downStep:number;moved:boolean}|undefined;
  function go(i:number){
    const next=Math.max(0,Math.min(doc.pages.length-1,i));
    if(next!==index)jump(doc,next);
  }
  function down(e:PointerEvent){
    if(drag || e.button!==0 || doc.pages.length<2)return;
    suppressClick=false;
    (e.currentTarget as HTMLButtonElement).setPointerCapture(e.pointerId);
    drag={id:e.pointerId,y:e.clientY,start:index,
      upStep:Math.max(2,Math.min(32,(e.clientY-8)/Math.max(1,doc.pages.length-index-1))),
      downStep:Math.max(2,Math.min(28,(innerHeight-e.clientY-4)/Math.max(1,index))),moved:false};
  }
  function move(e:PointerEvent){
    if(e.pointerId!==drag?.id || !drag)return;
    const dy=drag.y-e.clientY;
    if(Math.abs(dy)>4){drag.moved=true;expanded=true;}
    if(drag.moved)go(drag.start+Math.round(dy/(dy>=0?drag.upStep:drag.downStep)));
  }
  function up(e:PointerEvent){
    if(e.pointerId!==drag?.id || !drag)return;
    suppressClick=drag.moved;
    if(drag.moved)expanded=false;
    drag=undefined;
  }
  function key(e:KeyboardEvent){
    if(doc.pdfMode==='flip' && (e.key==='ArrowLeft' || e.key==='ArrowRight')){
      e.preventDefault();e.stopPropagation();go(index-index%2+(e.key==='ArrowLeft'?-2:2));return;
    }
    const actions:Record<string,number>={ArrowDown:index+1,ArrowUp:index-1,PageDown:index+1,PageUp:index-1,Home:0,End:doc.pages.length-1};
    if(e.key in actions){e.preventDefault();e.stopPropagation();go(actions[e.key]);}
    else if(e.key==='Escape'){expanded=false;host.querySelector('button')?.focus();}
  }
</script>
<svelte:window onpointerdown={e=>{if(!host?.contains(e.target as Node))expanded=false;}}/>
<div class="page-control" bind:this={host}>
  {#if expanded && doc.pages.length>1}
    <div class="page-rail material" use:glass>
      <input type="range" aria-label={tr("选择 PDF 页码")} aria-orientation="vertical" onkeydown={key} min="1" max={doc.pages.length} value={index+1} oninput={e=>go(+e.currentTarget.value-1)}/>
    </div>
  {/if}
  <div class="page-buttons">
  {#if doc.pdfMode==='flip'}<button class="material" use:glass disabled={index<2} aria-label={tr('上一页')} onclick={()=>go(index-index%2-2)}><Icon name="back"/></button>{/if}
  <button class="page-badge material" use:glass aria-label={tr("{0}，第 {1} 页，共 {2} 页",doc.name,index+1,doc.pages.length)}
    aria-expanded={expanded} onpointerdown={down} onpointermove={move} onpointerup={up} onlostpointercapture={()=>drag=undefined}
    onpointercancel={()=>{drag=undefined;expanded=false;}} onkeydown={key} onclick={e=>{if((!suppressClick || !e.detail) && doc.pages.length>1)expanded=!expanded;suppressClick=false;}}>
    {doc.pdfMode==='flip'?index-index%2+1:index+1}{#if doc.pdfMode==='flip' && index-index%2+1<doc.pages.length}–{index-index%2+2}{/if}<span aria-hidden="true">/</span>{doc.pages.length}
  </button>
  {#if doc.pdfMode==='flip'}<button class="material next" use:glass disabled={index-index%2+2>=doc.pages.length} aria-label={tr('下一页')} onclick={()=>go(index-index%2+2)}><Icon name="back"/></button>{/if}
  </div>
</div>
<style>
  .page-buttons{display:flex;gap:5px}
  .next :global(svg){rotate:180deg}
</style>
