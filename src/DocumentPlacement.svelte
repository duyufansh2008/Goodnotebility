<script lang="ts">
  import {tr} from './i18n';
  import { onMount, untrack } from 'svelte';
  import {imageTransform} from './blocks';
  import { isImage, pageFrames, type DocumentItem } from './documents';
  import type { Camera } from './ink';
  import Icon from './Icon.svelte';

  let {doc,camera,pan,confirm,cancel}:{doc:DocumentItem;camera:Camera;pan:(x:number,y:number)=>void;
    confirm:(doc:DocumentItem)=>void;cancel:()=>void}=$props();
  let dialog:HTMLDialogElement, sheets:HTMLDivElement;
  let current=$state.raw<DocumentItem>(untrack(()=>doc)),revealing=$state(false);
  let width=$state(window.innerWidth),height=$state(window.innerHeight);
  const frames=$derived(pageFrames(current));
  const visible=$derived(frames.filter((f,i)=>!i || ((f.box.bottom-camera.y)*camera.zoom>=-32 &&
    (f.box.y-camera.y)*camera.zoom<=height+32 && (f.box.right-camera.x)*camera.zoom>=-32 &&
    (f.box.x-camera.x)*camera.zoom<=width+32)));
  const contacts=new Map<number,{x:number;y:number}>();
  let pinch:ReturnType<typeof imageTransform>|undefined;
  const position=(e:PointerEvent)=>({x:camera.x+e.clientX/camera.zoom,y:camera.y+e.clientY/camera.zoom});
  onMount(()=>{dialog.showModal();dialog.querySelector<HTMLButtonElement>('.placement-page')?.focus({preventScroll:true});});
  function down(e:PointerEvent){
    if(revealing || e.button!==0 || contacts.size>=(isImage(current)?2:1) ||
      (e.target instanceof Element && e.target.closest('.placement-actions')))return;
    contacts.set(e.pointerId,position(e));
    if(contacts.size===2 && isImage(current)){
      const [a,b]=contacts.values();pinch=imageTransform(current,a,b);
    }
    dialog.setPointerCapture(e.pointerId);e.preventDefault();
  }
  function move(e:PointerEvent){
    const old=contacts.get(e.pointerId);
    if(!old || revealing)return;
    const p=position(e);
    contacts.set(e.pointerId,p);
    if(pinch){const [a,b]=contacts.values();current=pinch(a,b);}
    else current={...current,x:current.x+p.x-old.x,y:current.y+p.y-old.y};
  }
  function stop(e:PointerEvent){
    if(e.type==='pointerup')move(e);
    if(contacts.delete(e.pointerId))pinch=undefined;
  }
  function key(e:KeyboardEvent){
    if(revealing || !(e.target instanceof Element) || !e.target.closest('.placement-page'))return;
    const step=(e.shiftKey?10:1)/camera.zoom;
    if(e.key==='ArrowLeft')current={...current,x:current.x-step};
    else if(e.key==='ArrowRight')current={...current,x:current.x+step};
    else if(e.key==='ArrowUp')current={...current,y:current.y-step};
    else if(e.key==='ArrowDown')current={...current,y:current.y+step};
    else return;
    e.preventDefault();
  }
  async function place(){
    if(revealing)return;
    revealing=true;
    if(!matchMedia('(prefers-reduced-motion: reduce)').matches){
      const animations=Array.from(sheets.children,page=>page.animate([
        {backgroundColor:'rgb(221 234 247 / .42)'},
        {backgroundColor:'#f7fbff',offset:.55},
        {backgroundColor:'#fff',borderColor:'transparent',boxShadow:'0 1px 5px #202c421f'}
      ],{duration:200,easing:'ease-out',fill:'forwards'}));
      await Promise.all(animations.map(a=>a.finished.catch(()=>{})));
    }
    confirm(current);
  }
</script>

<svelte:window bind:innerWidth={width} bind:innerHeight={height}/>
<dialog bind:this={dialog} class="placement" aria-label={tr("放置 ")+doc.name} aria-describedby="place-hint"
  onpointerdown={down} onpointermove={move} onpointerup={stop} onpointercancel={stop} onlostpointercapture={stop}
  onkeydown={key} oncancel={e=>{e.preventDefault();if(!revealing)cancel();}}>
  <div bind:this={sheets} class="placement-sheets" class:revealing>
    {#each visible as f (f.index)}
      <button class="placement-page" aria-label={tr("拖动资料或使用方向键调整位置")}
        style:left={(f.rect.x-camera.x)*camera.zoom+'px'} style:top={(f.rect.y-camera.y)*camera.zoom+'px'}
        style:transform-origin="0 0" style:transform={current.rotation?'rotate('+current.rotation+'rad)':null}
        style:width={f.page.width*camera.zoom+'px'} style:height={f.page.height*camera.zoom+'px'}>
        {#if isImage(current)}<img src={f.page.image} alt="" draggable="false"/>{/if}
      </button>
    {/each}
  </div>
  <div class="placement-actions material">
    <span id="place-hint">{isImage(current)?tr("双指缩放、旋转"):tr("拖动调整位置")}</span>
    <button disabled={revealing} onclick={cancel}>{tr("取消")}</button>
    <button class="place-confirm" disabled={revealing} onclick={place}><Icon name="check"/>{tr("确认放置")}</button>
  </div>
</dialog>

<style>
  .placement-page img{display:block;width:100%;height:100%;pointer-events:none}
</style>
