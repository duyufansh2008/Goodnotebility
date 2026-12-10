<script lang="ts">
  import { pageFrames, type DocumentItem } from './documents';
  import type { Camera } from './ink';
  import PageScrubber from './PageScrubber.svelte';
  import { glassPage } from './glass';
  let {documents,camera,jump,arriving=''}:{arriving?:string;documents:DocumentItem[];camera:Camera;jump:(doc:DocumentItem,index:number)=>void}=$props();
  let width=$state(window.innerWidth),height=$state(window.innerHeight);
  const frames=$derived(documents.flatMap(doc=>pageFrames(doc).map((frame,i)=>({...frame,doc,index:i,id:doc.id+'-'+i,label:doc.name+' · '+(i+1)}))));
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
</script>
<svelte:window bind:innerWidth={width} bind:innerHeight={height}/>
<div class="document-layer" style:transform={'matrix('+[camera.zoom,0,0,camera.zoom,-camera.x*camera.zoom,-camera.y*camera.zoom].join(',')+')'}>
  {#each visible as f (f.id)}
    <img class="document-page" class:arriving={f.doc.id===arriving} use:glassPage={f.box} src={f.page.image} alt={f.label} draggable="false"
      style:left={f.box.x+'px'} style:top={f.box.y+'px'} style:width={f.page.width+'px'} style:height={f.page.height+'px'}/>
  {/each}
</div>
{#if current}
  {#key current.doc.id}<PageScrubber doc={current.doc} index={current.index} {jump}/>{/key}
{/if}
