<script lang="ts">
  import { pageFrames, type DocumentItem } from './documents';
  import type { Camera } from './ink';
  import PageScrubber from './PageScrubber.svelte';
  import { glassPage } from './glass';
  import { pageImage } from './local-media';
  let {documents,camera,jump,arriving=''}:{arriving?:string;documents:DocumentItem[];camera:Camera;jump:(doc:DocumentItem,index:number)=>void}=$props();
  let width=$state(window.innerWidth),height=$state(window.innerHeight);
  const frames=$derived(documents.flatMap(doc=>pageFrames(doc).map(f=>({...f,id:doc.id+'-'+f.index,label:doc.name+' · '+(f.index+1)}))));
  const visible=$derived(frames.filter(({box})=>box.right>camera.x && box.bottom>camera.y &&
    box.x<camera.x+width/camera.zoom && box.y<camera.y+height/camera.zoom));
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
  function pageSource(img:HTMLImageElement,initial:typeof frames[number]){
    let previous:typeof initial|undefined,stop=new AbortController();
    function update(frame:typeof initial){
      if(previous?.page.image===frame.page.image && previous?.doc.original===frame.doc.original && previous?.index===frame.index)return;
      previous=frame;stop.abort();stop=new AbortController();
      const {signal}=stop;
      if(frame.page.image){img.src=frame.page.image;return;}
      img.removeAttribute('src');
      void pageImage(frame.doc,frame.index,signal).then(url=>{
        if(!signal.aborted)img.src=url;
      }).catch(()=>{if(!signal.aborted)img.alt=frame.label+'（页图读取失败）';});
    }
    update(initial);
    return {update,destroy:()=>stop.abort()};
  }
  $effect(()=>{
    const active=current;
    if(!active || active.page.image)return;
    const shown=visible.filter(f=>f.doc===active.doc);
    const neighbors=[shown[shown.length-1].index+1,shown[0].index-1]
      .filter(i=>i>=0 && i<active.doc.pages.length);
    const stop=new AbortController();
    const timer=setTimeout(async()=>{
      for(const i of neighbors){
        if(stop.signal.aborted)break;
        try{await pageImage(active.doc,i,stop.signal);}catch{/* Visible pages retry on entry. */}
      }
    },180);
    return ()=>{clearTimeout(timer);stop.abort();};
  });
</script>
<svelte:window bind:innerWidth={width} bind:innerHeight={height}/>
<div class="document-layer" style:transform={'matrix('+[camera.zoom,0,0,camera.zoom,-camera.x*camera.zoom,-camera.y*camera.zoom].join(',')+')'}>
  {#each visible as f (f.id)}
    <img class="document-page" class:arriving={f.doc.id===arriving} use:glassPage={f} use:pageSource={f} alt={f.label} draggable="false"
      style:left={f.rect.x+'px'} style:top={f.rect.y+'px'} style:width={f.page.width+'px'} style:height={f.page.height+'px'}
      style:transform={f.doc.rotation?`rotate(${f.doc.rotation}rad)`:null} style:transform-origin={`0 ${f.doc.y-f.rect.y}px`}/>
  {/each}
</div>
{#if current}
  {#key current.doc.id}<PageScrubber doc={current.doc} index={current.index} {jump}/>{/key}
{/if}
