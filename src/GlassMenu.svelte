<script lang="ts">
  import { onMount, type Snippet } from 'svelte';
  import { cubicOut } from 'svelte/easing';
  import { glass } from './glass';

  let {id,trigger,children,close}:{id:string;trigger:HTMLButtonElement;children:Snippet;close:()=>void}=$props();
  let surface:HTMLDivElement;
  const items=()=>Array.from(surface.querySelectorAll<HTMLElement>('[role=menuitem]:not(:disabled)'));
  function grow(node:HTMLElement,{duration}:{duration:number}){
    if(!trigger || matchMedia('(prefers-reduced-motion: reduce)').matches)return {duration:0};
    const a=trigger.getBoundingClientRect(),b=node.getBoundingClientRect();
    const dx=a.left+a.width/2-b.left-b.width/2,dy=a.top+a.height/2-b.top-b.height/2;
    return {duration,easing:cubicOut,css:(t:number,u:number)=>`transform:translate(${u*dx}px,${u*dy}px) scale(${t+u*a.width/b.width},${t+u*a.height/b.height});opacity:${.24+.76*t}`};
  }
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
  onMount(()=>{
    items()[0]?.focus({preventScroll:true});
    function outside(e:Event){
      if(!surface.inert && !surface.contains(e.target as Node) && !trigger?.contains(e.target as Node))close();
    }
    document.addEventListener('pointerdown',outside,true);
    document.addEventListener('focusin',outside);
    return ()=>{document.removeEventListener('pointerdown',outside,true);document.removeEventListener('focusin',outside);};
  });
</script>
<div class="menu-position">
  <div class="glass-menu material" use:glass {id} bind:this={surface} role="menu" tabindex="-1" aria-label={trigger?.getAttribute('aria-label')} onkeydown={key}
    transition:grow|global={{duration:250}}>
    <div class="menu-scroll" role="presentation">{@render children()}</div>
  </div>
</div>
