<script lang="ts">
  import type { Snippet } from 'svelte';
  import { glass } from './glass';
  import {plainControls} from './glass-effects';

  let {id,trigger,children,close,open}:{open:boolean;id:string;trigger:HTMLButtonElement;children:Snippet;close:()=>void}=$props();
  let surface=$state<HTMLDivElement>(),list=$state<HTMLDivElement>(),skin=$state<HTMLDivElement>();
  let mounted=$state(false);
  let motion:ReturnType<typeof import('./menu-motion').menuMotion>|undefined;
  const items=()=>Array.from(surface?.querySelectorAll<HTMLElement>('[role=menuitem]:not(:disabled)') ?? []);

  $effect.pre(()=>{
    if(plainControls){mounted=open;return;}
    if(open)mounted=true;
    motion?.target(open);
  });
  // The DOM, spring and its velocity survive a close that is turned around halfway.
  $effect(()=>{
    const node=surface,button=trigger,content=list,back=skin;
    if(plainControls || !node || !button || !content || !back)return;
    let gone=false;
    void import('./menu-motion').then(({menuMotion})=>{
      if(gone)return;
      motion=menuMotion(node,content,back,button,()=>{if(!open)mounted=false;});
      motion.target(open);
    }).catch(()=>{if(!gone){node.dataset.fallback='';if(!open)mounted=false;}});
    return ()=>{gone=true;motion?.dispose();motion=undefined;};
  });
  let search='',last=0;
  function key(e:KeyboardEvent){
    if(e.key==='Escape'){e.preventDefault();e.stopPropagation();close();trigger?.focus();return;}
    if((e.target as HTMLElement)?.closest('input,select,[contenteditable=true]') || e.metaKey || e.ctrlKey || e.altKey)return;
    const all=items(),i=all.indexOf(document.activeElement as HTMLElement);
    if(!all.length)return;
    let next:HTMLElement|undefined;
    switch(e.key){
      case 'ArrowDown':next=all[(i+1)%all.length];break;
      case 'ArrowUp':next=all[(i-1+all.length)%all.length];break;
      case 'Home':next=all[0];break;
      case 'End':next=all.at(-1);break;
      default:
        if(e.key.length!==1 || e.key===' ')return;
        const now=performance.now();
        search=(now-last<550?search:'')+e.key.toLocaleLowerCase();last=now;
        next=[...all.slice(i+1),...all.slice(0,i+1)].find(el=>el.textContent.trim().toLocaleLowerCase().startsWith(search));
    }
    if(next){e.preventDefault();e.stopPropagation();next.focus();}
  }
  $effect(()=>{
    const node=surface;
    if(!open){
      if(node?.contains(document.activeElement))trigger?.focus({preventScroll:true});
      if(node?.hasAttribute('data-fallback'))mounted=false;
      return;
    }
    if(!node)return;
    items()[0]?.focus({preventScroll:true});
    function outside(e:Event){
      if(node && !node.inert && !node.contains(e.target as Node) && !trigger?.contains(e.target as Node))close();
    }
    document.addEventListener('pointerdown',outside,true);
    document.addEventListener('focusin',outside);
    return ()=>{document.removeEventListener('pointerdown',outside,true);document.removeEventListener('focusin',outside);};
  });
</script>
{#if mounted}
  <div class="menu-position">
    <div class="glass-menu" {id} bind:this={surface} role="menu" tabindex="-1" data-fallback={plainControls ? "" : undefined} inert={!open} aria-label={trigger?.getAttribute('aria-label')} onkeydown={key}>
      <div class="menu-skin material" bind:this={skin} use:glass aria-hidden="true"></div>
      <div class="menu-list" bind:this={list}><div class="menu-scroll" role="presentation">{@render children()}</div></div>
    </div>
  </div>
{/if}
