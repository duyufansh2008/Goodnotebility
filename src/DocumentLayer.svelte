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
  // Keep the next screen of images decoded while the viewport moves. Limit the
  // extra pages so zooming out over several large PDFs stays within the cache budget.
  const mounted=$derived.by(()=>{
    const onscreen=new Set(visible),w=width/camera.zoom,h=height/camera.zoom;
    const nearby=frames.filter(f=>!onscreen.has(f)).map(f=>{
      const b=f.box;
      const dx=Math.max(camera.x-b.right,0,b.x-camera.x-w)/w;
      const dy=Math.max(camera.y-b.bottom,0,b.y-camera.y-h)/h;
      return {f,distance:Math.max(dx,dy)};
    }).filter(p=>p.distance<=1).sort((a,b)=>a.distance-b.distance).slice(0,4);
    for(const {f} of nearby)onscreen.add(f);
    return frames.filter(f=>onscreen.has(f));
  });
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
      async function load(){
        if(signal.aborted)return;
        try{
          const url=await pageImage(frame.doc,frame.index,signal);
          if(!signal.aborted)img.src=url;
        }catch{if(!signal.aborted)img.alt=frame.label+'（页图读取失败）';}
      }
      if(visible.includes(frame))load();else setTimeout(load,0);
    }
    update(initial);
    return {update,destroy:()=>stop.abort()};
  }
</script>
<svelte:window bind:innerWidth={width} bind:innerHeight={height}/>
<div class="document-layer" style:transform={'matrix('+[camera.zoom,0,0,camera.zoom,-camera.x*camera.zoom,-camera.y*camera.zoom].join(',')+')'}>
  {#each mounted as f (f.id)}
    <img class="document-page" class:arriving={f.doc.id===arriving} use:glassPage={f} use:pageSource={f} alt={f.label} draggable="false"
      style:left={f.rect.x+'px'} style:top={f.rect.y+'px'} style:width={f.page.width+'px'} style:height={f.page.height+'px'}
      style:transform={f.doc.rotation?`rotate(${f.doc.rotation}rad)`:null} style:transform-origin={`0 ${f.doc.y-f.rect.y}px`}/>
  {/each}
</div>
{#if current}
  {#key current.doc.id}<PageScrubber doc={current.doc} index={current.index} {jump}/>{/key}
{/if}
