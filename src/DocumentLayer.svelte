<script lang="ts">
  import { pageFrames, type DocumentItem } from './documents';
  import { overlap, type Camera } from './ink';
  import { glassPage } from './glass';
  let {documents,camera}:{documents:DocumentItem[];camera:Camera}=$props();
  let width=$state(window.innerWidth),height=$state(window.innerHeight);
  const frames=$derived(documents.flatMap(doc=>pageFrames(doc).map((frame,i)=>({...frame,id:doc.id+'-'+i,label:doc.name+' · '+(i+1)}))));
  const visible=$derived(frames.filter(f=>overlap(f.box,{x:camera.x,y:camera.y,right:camera.x+width/camera.zoom,bottom:camera.y+height/camera.zoom})));
</script>
<svelte:window bind:innerWidth={width} bind:innerHeight={height}/>
<div class="document-layer" style:transform={'matrix('+[camera.zoom,0,0,camera.zoom,-camera.x*camera.zoom,-camera.y*camera.zoom].join(',')+')'}>
  {#each visible as f (f.id)}
    <img class="document-page" use:glassPage={f.box} src={f.page.image} alt={f.label} draggable="false"
      style:left={f.box.x+'px'} style:top={f.box.y+'px'} style:width={f.page.width+'px'} style:height={f.page.height+'px'}/>
  {/each}
</div>
