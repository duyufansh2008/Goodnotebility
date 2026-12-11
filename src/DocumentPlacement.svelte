<script lang="ts">
  import {tr} from './i18n';
  import { onMount } from 'svelte';
  import { pageFrames, type DocumentItem } from './documents';
  import type { Camera } from './ink';
  import Icon from './Icon.svelte';

  let {doc,camera,pan,confirm,cancel}:{doc:DocumentItem;camera:Camera;pan:(x:number,y:number)=>void;
    confirm:(doc:DocumentItem)=>void;cancel:()=>void}=$props();
  let dialog:HTMLDialogElement, sheets:HTMLDivElement;
  let dx=$state(0),dy=$state(0),revealing=$state(false);
  let drag:{id:number;x:number;y:number;moveFile:boolean}|undefined;
  let width=$state(innerWidth),height=$state(innerHeight);
  const frames=$derived(pageFrames(doc));
  const visible=$derived(frames.filter(({box:b})=>
    b.right+dx>=camera.x && b.x+dx<=camera.x+width/camera.zoom &&
    b.bottom+dy>=camera.y && b.y+dy<=camera.y+height/camera.zoom));
  onMount(()=>{dialog.showModal();dialog.querySelector<HTMLButtonElement>('.placement-page')?.focus({preventScroll:true});});
  function down(e:PointerEvent){
    if(revealing || drag || e.button!==0 || !(e.target instanceof Element) || e.target.closest('.placement-actions'))return;
    drag={id:e.pointerId,x:e.clientX,y:e.clientY,moveFile:!!e.target.closest('.placement-page')};
    dialog.setPointerCapture(e.pointerId);e.preventDefault();
  }
  function move(e:PointerEvent){
    if(!drag || drag.id!==e.pointerId)return;
    const x=(e.clientX-drag.x)/camera.zoom,y=(e.clientY-drag.y)/camera.zoom;
    drag.x=e.clientX;drag.y=e.clientY;
    if(drag.moveFile){dx+=x;dy+=y;}else pan(-x,-y);
  }
  function stop(e:PointerEvent){if(drag?.id===e.pointerId)drag=undefined;}
  function key(e:KeyboardEvent){
    if(revealing || !(e.target instanceof Element) || !e.target.closest('.placement-page'))return;
    const step=(e.shiftKey?10:1)/camera.zoom;
    if(e.key==='ArrowLeft')dx-=step;
    else if(e.key==='ArrowRight')dx+=step;
    else if(e.key==='ArrowUp')dy-=step;
    else if(e.key==='ArrowDown')dy+=step;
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
    confirm({...doc,x:doc.x+dx,y:doc.y+dy});
  }
</script>

<svelte:window bind:innerWidth={width} bind:innerHeight={height}/>
<dialog bind:this={dialog} class="placement" aria-label={tr("放置 ")+doc.name} aria-describedby="place-hint"
  onpointerdown={down} onpointermove={move} onpointerup={stop} onpointercancel={stop} onlostpointercapture={stop}
  onkeydown={key} oncancel={e=>{e.preventDefault();if(!revealing)cancel();}}>
  <div bind:this={sheets} class="placement-sheets" class:revealing>
    {#each visible as f (f)}
      <button class="placement-page" aria-label={tr("拖动资料或使用方向键调整位置")}
        style:left={(f.box.x+dx-camera.x)*camera.zoom+'px'} style:top={(f.box.y+dy-camera.y)*camera.zoom+'px'}
        style:width={f.page.width*camera.zoom+'px'} style:height={f.page.height*camera.zoom+'px'}></button>
    {/each}
  </div>
  <div class="placement-actions material">
    <span id="place-hint">{tr("拖动调整位置")}</span>
    <button disabled={revealing} onclick={cancel}>{tr("取消")}</button>
    <button class="place-confirm" disabled={revealing} onclick={place}><Icon name="check"/>{tr("确认放置")}</button>
  </div>
</dialog>
