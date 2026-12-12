<script lang="ts">
  import {tr} from './i18n';
  import type {Snippet} from 'svelte';
  import { pageFrames, type DocumentItem } from './documents';
  import type { Camera } from './ink';
  import PageScrubber from './PageScrubber.svelte';
  import { glassPage } from './glass';
  import { pageImage } from './local-media';
  let {documents,camera,jump,children,arriving=''}:{children:Snippet;arriving?:string;documents:DocumentItem[];camera:Camera;jump:(doc:DocumentItem,index:number)=>void}=$props();
  let width=$state(window.innerWidth),height=$state(window.innerHeight);
  const frames=$derived(documents.flatMap(doc=>pageFrames(doc).map(f=>({...f,id:doc.id+'-'+f.index,label:doc.name+' · '+(f.index+1)}))));
  // A single pass keeps the visible pages and the four nearest prefetch candidates.
  // Frame indexes preserve the document paint order, including overlapping pages.
  const viewPages=$derived.by(()=>{
    const visible:typeof frames=[],indexes:number[]=[],nearby:{index:number;distance:number}[]=[];
    const w=width/camera.zoom,h=height/camera.zoom,right=camera.x+w,bottom=camera.y+h;
    for(let index=0;index<frames.length;index++){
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
    for(const {index} of nearby){
      const at=indexes.findIndex(i=>i>index);
      indexes.splice(at<0?indexes.length:at,0,index);
    }
    return {visible,mounted:indexes.map(i=>frames[i])};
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
        }catch{if(!signal.aborted)img.alt=frame.label+tr("（页图读取失败）");}
      }
      if(visible.includes(frame))load();else setTimeout(load,0);
    }
    update(initial);
    return {update,destroy:()=>stop.abort()};
  }
</script>
<svelte:window bind:innerWidth={width} bind:innerHeight={height}/>
<div class="document-layer" style:will-change="transform" style:transform={'matrix('+[camera.zoom,0,0,camera.zoom,-camera.x*camera.zoom,-camera.y*camera.zoom].join(',')+')'}>
  {#each mounted as f (f.id)}
    <img class="document-page" class:arriving={f.doc.id===arriving} use:glassPage={f} use:pageSource={f} alt={f.label} draggable="false"
      style:left={f.rect.x+'px'} style:top={f.rect.y+'px'} style:width={f.page.width+'px'} style:height={f.page.height+'px'}
      style:transform={f.doc.rotation?`rotate(${f.doc.rotation}rad)`:null} style:transform-origin={`0 ${f.doc.y-f.rect.y}px`}/>
  {/each}
  {@render children()}
</div>
{#if current}
  {#key current.doc.id}<PageScrubber doc={current.doc} index={current.index} {jump}/>{/key}
{/if}
