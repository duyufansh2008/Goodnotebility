<script lang="ts">
  import {tr} from '../locales/i18n';
  import type {Snippet} from 'svelte';
  import {drawPageMarks,pageMarks} from './pdf-ink';
  import { visibleFrames, type DocumentItem,type PageFrame } from './documents';
  import type { Camera,Stroke } from '../ink/ink';
  import PageScrubber from './PageScrubber.svelte';
  import { glassPage } from '../components/glass';
  import { untrack } from 'svelte';
  let {documents,camera,jump,children,turns,ink,arriving=''}:{turns:Map<string,number>;ink:Stroke[];children:Snippet;arriving?:string;documents:DocumentItem[];camera:Camera;jump:(doc:DocumentItem,index:number)=>void}=$props();
  let width=$state(window.innerWidth),height=$state(window.innerHeight);
  const frames=$derived(documents.flatMap(doc=>visibleFrames(doc,turns.get(doc.id)).map(f=>({...f,id:doc.id+'-'+f.index,label:doc.name+' · '+(f.index+1)}))));
  // The ordered page list of each document admits a binary search. Only
  // visit the range in the viewport and one screen of prefetch on either side.
  const ranges=$derived.by(()=>{
    const spans:{start:number;end:number;ordered:boolean}[]=[];
    for(let start=0;start<frames.length;){
      let end=start+1;
      while(end<frames.length && frames[end].doc===frames[start].doc)end++;
      spans.push({start,end,ordered:!frames[start].doc.rotation && frames[start].doc.pdfMode!=='double' && frames[start].doc.pdfMode!=='flip'});start=end;
    }
    return spans;
  });
  const marks=$derived(pageMarks(ink));
  function annotate(canvas:HTMLCanvasElement,initial:{frame:PageFrame;strokes:Stroke[]}){
    let previous:Stroke[]|undefined;
    const update=({frame,strokes}:typeof initial)=>{
      // Moving and rotating the PDF only changes its CSS transform.
      if(strokes!==previous){drawPageMarks(canvas,frame,strokes);previous=strokes;}
    };
    update(initial);return {update};
  }
  let lastMounted:typeof frames=[];
  // Keep the visible pages and the four nearest prefetch candidates.
  // Frame indexes preserve the document paint order, including overlapping pages.
  const viewPages=$derived.by(()=>{
    const visible:typeof frames=[],indexes:number[]=[],nearby:{index:number;distance:number}[]=[];
    const w=width/camera.zoom,h=height/camera.zoom,right=camera.x+w,bottom=camera.y+h;
    for(const span of ranges){
      let lo=span.start,hi=span.end;
      while(span.ordered && lo<hi){
        const mid=(lo+hi)>>>1;
        if(frames[mid].box.bottom<camera.y-h)lo=mid+1;
        else hi=mid;
      }
      for(let index=lo;index<span.end && (!span.ordered || frames[index].box.y<=bottom+h);index++){
        const frame=frames[index],b=frame.box;
        if(b.right>camera.x && b.bottom>camera.y && b.x<right && b.y<bottom){
          visible.push(frame);indexes.push(index);continue;
        }
        const distance=Math.max(0,(camera.x-b.right)/w,(b.x-right)/w,(camera.y-b.bottom)/h,(b.y-bottom)/h);
        if(distance>1 || nearby.length===4 && distance>=nearby[3].distance)continue;
        const at=nearby.findIndex(p=>p.distance>distance);
        nearby.splice(at<0?nearby.length:at,0,{index,distance});
        if(nearby.length>4)nearby.pop();
      }
    }
    for(const {index} of nearby){
      const at=indexes.findIndex(i=>i>index);
      indexes.splice(at<0?indexes.length:at,0,index);
    }
    if(indexes.length!==lastMounted.length || indexes.some((index,i)=>frames[index]!==lastMounted[i])){
      lastMounted=indexes.map(i=>frames[i]);
    }
    return {visible,mounted:lastMounted};
  });
  const visible=$derived(viewPages.visible),mounted=$derived(viewPages.mounted);
  const current=$derived.by(()=>{
    const cx=camera.x+width/(2*camera.zoom),cy=camera.y+height/(2*camera.zoom);
    let best:typeof frames[number]|undefined,nearest=Infinity,center=Infinity;
    for(const f of visible){
      if(f.doc.kind!=='pdf')continue;
      const b=f.box;
      const distance=Math.max(b.x-cx,0,cx-b.right)**2+Math.max(b.y-cy,0,cy-b.bottom)**2;
      const middle=((b.x+b.right)/2-cx)**2+((b.y+b.bottom)/2-cy)**2;
      if(distance<nearest || (distance===nearest && middle<=center)){best=f;nearest=distance;center=middle;}
    }
    return best;
  });
  // Prioritize visible pages over speculative work, including on a jump.
  let failed=$state.raw(new Map<string,()=>void>());
  const retry=$derived(visible.find(f=>failed.has(f.id)));
  function pageSource(host:HTMLDivElement,initial:typeof frames[number]){
    let frame=$state.raw(initial),controller:AbortController|undefined,glass:ReturnType<typeof glassPage>|undefined;
    let timer:ReturnType<typeof setTimeout>|undefined;
    function forgetFailure(){
      if(failed.delete(frame.id))failed=new Map(failed);
    }
    function clear(){
      forgetFailure();
      clearTimeout(timer);controller?.abort();controller=undefined;
      glass?.destroy();glass=undefined;
      host.replaceChildren();delete host.dataset.ready;
    }
    async function load(){
      forgetFailure();timer=undefined;host.setAttribute('aria-label',frame.label);
      controller=new AbortController();
      const {signal}=controller;
      try{
        const {pageSurface}=await import('./pdf-import');
        if(signal.aborted)return;
        const cached=await pageSurface(frame.doc.original!,frame.index,signal);
        if(signal.aborted)return;
        let canvas=cached;
        // Two copies of the same file may be visible on different boards.
        if(cached.isConnected){
          canvas=document.createElement('canvas');
          canvas.width=cached.width;canvas.height=cached.height;
          canvas.getContext('2d')!.drawImage(cached,0,0);
        }
        host.replaceChildren(canvas);host.dataset.ready='';
        glass=glassPage(canvas,frame);
      }catch{
        if(signal.aborted)return;
        controller=undefined;
        host.setAttribute('aria-label',frame.label+tr('（页图读取失败）'));
        failed=new Map(failed).set(frame.id,()=>void load());
      }
    }
    function update(next:typeof initial){
      if(frame.doc.original!==next.doc.original || frame.index!==next.index)clear();
      frame=next;
      glass?.update(frame);
      if(controller || failed.has(frame.id))return;
      if(visible.includes(frame)){clearTimeout(timer);void load();}
      else timer??=setTimeout(load,100);
    }
    $effect(()=>{
      const inView=visible.includes(frame);
      if(inView)untrack(()=>{if(timer!==undefined){clearTimeout(timer);void load();}});
    });
    update(initial);
    return {update,destroy:clear};
  }
</script>
<svelte:window bind:innerWidth={width} bind:innerHeight={height}/>
<div class="document-layer" style:will-change="transform" style:transform={'matrix('+[camera.zoom,0,0,camera.zoom,-camera.x*camera.zoom,-camera.y*camera.zoom].join(',')+')'}>
  {#each mounted as f (f.id)}
    {#if !f.page.image && f.doc.kind==='pdf' && f.doc.original}
      <div class="document-page" class:arriving={f.doc.id===arriving} use:pageSource={f} role="img" aria-label={f.label}
        style:left={f.rect.x+'px'} style:top={f.rect.y+'px'} style:width={f.page.width+'px'} style:height={f.page.height+'px'}
        style:transform={f.doc.rotation?`rotate(${f.doc.rotation}rad)`:null} style:transform-origin={`${f.doc.x-f.rect.x}px ${f.doc.y-f.rect.y}px`}></div>
    {:else}
    <img class="document-page" class:video-cover={f.doc.kind==='video'} class:arriving={f.doc.id===arriving} use:glassPage={f} src={f.page.image} alt={f.label} draggable="false"
      style:left={f.rect.x+'px'} style:top={f.rect.y+'px'} style:width={f.page.width+'px'} style:height={f.page.height+'px'}
      style:transform={f.doc.rotation?`rotate(${f.doc.rotation}rad)`:null} style:transform-origin={`${f.doc.x-f.rect.x}px ${f.doc.y-f.rect.y}px`}/>
    {/if}
    {@const strokes=marks.get(f.id)}
    {#if f.doc.kind==='pdf' && strokes}
      <canvas class="pdf-ink" aria-hidden="true" use:annotate={{frame:f,strokes}}
        style:left={f.rect.x+'px'} style:top={f.rect.y+'px'} style:width={f.page.width+'px'} style:height={f.page.height+'px'}
        style:transform={f.doc.rotation?'rotate('+f.doc.rotation+'rad)':null}
        style:transform-origin={(f.doc.x-f.rect.x)+'px '+(f.doc.y-f.rect.y)+'px'}></canvas>
    {/if}
  {/each}
  {@render children()}
</div>
{#if retry}
  <div class="notice material retry" role="alert">
    {retry.label}{tr('（页图读取失败）')}
    <button type="button" onclick={()=>retry && failed.get(retry.id)?.()}>{tr('重新加载此页')}</button>
  </div>
{/if}
{#if current}
  {#key current.doc.id}<PageScrubber doc={current.doc} index={current.index} {jump}/>{/key}
{/if}

<style>
  .pdf-ink{position:absolute;pointer-events:none;mix-blend-mode:multiply}
  .notice.retry{top:auto;bottom:max(80px,env(safe-area-inset-bottom));left:50%;transform:translateX(-50%);width:max-content;max-width:75%;pointer-events:auto}
  .retry button{display:block;margin:auto;color:inherit;font-weight:600;text-decoration:underline;min-height:44px}
</style>
