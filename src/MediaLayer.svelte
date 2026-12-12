<script lang="ts">
  import {onDestroy} from 'svelte';
  import type {Camera,Box} from './ink';
  import type {DocumentItem} from './documents';
  import {fileBytes} from './local-media';
  import {tr} from './i18n';
  import {glass} from './glass';
  import {pageFrames} from './documents';

  let {documents,camera,openBook,reading,fitMedia}:{fitMedia:(box:Box)=>void;documents:DocumentItem[];camera:Camera;openBook:(doc:DocumentItem)=>void;reading:string}=$props();
  let width=$state(window.innerWidth),height=$state(window.innerHeight);
  let playing=$state(''),url=$state(''),error=$state('');
  let player=$state<HTMLVideoElement>();
  const media=$derived(documents.filter(d=>d.kind==='video' || d.kind==='epub'));
  const visible=$derived(media.filter(d=>{
    if(d.id===reading)return false;
    const b=pageFrames(d)[0].box;
    return b.right>camera.x && b.bottom>camera.y && (b.x-camera.x)*camera.zoom<width && (b.y-camera.y)*camera.zoom<height;
  }));
  function stop(){
    player?.pause();playing='';error='';
    if(url)URL.revokeObjectURL(url);
    url='';
  }
  onDestroy(stop);
  $effect(()=>{if(playing && !visible.some(d=>d.id===playing))stop();});
  function open(doc:DocumentItem){
    stop();
    if(doc.kind==='epub'){openBook(doc);return;}
    fitMedia(pageFrames(doc)[0].box);playing=doc.id;
    try{url=URL.createObjectURL(new Blob([fileBytes(doc.original!)],{type:doc.videoType}));}
    catch{error=tr('视频文件无法读取');}
  }
  function skip(delta:number){
    if(player && Number.isFinite(player.duration))player.currentTime=Math.max(0,Math.min(player.duration,player.currentTime+delta));
  }
</script>
<svelte:window bind:innerWidth={width} bind:innerHeight={height}/>
{#each visible as doc (doc.id)}
  {@const page=doc.pages[0]}
  <div class="board-media" style:transform-origin="0 0" style:transform={doc.rotation?`rotate(${doc.rotation}rad)`:null} style:left={(doc.x-camera.x)*camera.zoom+'px'} style:top={(doc.y-camera.y)*camera.zoom+'px'}
    style:width={page.width*camera.zoom+'px'} style:height={page.height*camera.zoom+'px'}>
    {#if playing===doc.id}
      {#if error}<span role="alert">{error}</span>
      {:else}
        <!-- svelte-ignore a11y_media_has_caption (local user video) -->
        <video bind:this={player} src={url} poster={page.image} controls autoplay playsinline aria-label={doc.name}
          onerror={()=>error=tr('浏览器无法播放此视频，请转存为兼容的 MP4 或 WebM')}></video>
      {/if}
      <div class="video-actions material" use:glass>
        <button aria-label={tr('快退 10 秒')} onclick={()=>skip(-10)}>−10</button>
        <button aria-label={tr('快进 10 秒')} onclick={()=>skip(10)}>+10</button>
        <button aria-label={tr('关闭视频')} onclick={stop}>×</button>
      </div>
    {:else}
      <button class="material open" use:glass onclick={()=>open(doc)} aria-label={(doc.kind==='epub'?tr('打开书籍'):tr('播放视频'))+' · '+doc.name}>
        {#if doc.kind==='epub'}{tr('打开书籍')}{:else}<svg viewBox="0 0 24 24" aria-hidden="true"><path fill="currentColor" d="M6 4Q6 2 8 3L21 11Q22 12 21 13L8 21Q6 22 6 20Z"/></svg>{/if}
      </button>
    {/if}
  </div>
{/each}
<style>
  .board-media{position:absolute;display:grid;place-items:center;pointer-events:none;color:#14253a}
  .board-media button,.board-media video{pointer-events:auto}
  video{position:absolute;inset:0;width:100%;height:100%;background:#111;touch-action:manipulation}
  .video-actions{display:flex;position:absolute;top:8px;left:50%;transform:translateX(-50%);font-variant-numeric:tabular-nums}
  .video-actions button,.open{font-weight:600;background-color:#ffffff85}
  .open{font-size:15px;padding:0 16px;white-space:nowrap;align-self:end;margin-bottom:min(10%,24px)}
  .open:has(svg){align-self:center;margin:0;height:56px;width:56px;border-radius:50%}
  svg{width:24px}
  [role=alert]{background:white;border-radius:16px;padding:12px}
</style>
