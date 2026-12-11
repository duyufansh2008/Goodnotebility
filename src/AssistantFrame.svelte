<script lang="ts">
  import {onMount,untrack,type Snippet} from 'svelte';
  import type {Camera} from './ink';
  import type {Anchor} from './ai-gesture';
  import AssistantMark from './AssistantMark.svelte';
  import {glass} from './glass';

  let {anchor,camera,auto,board,restore,label,close,children}:{anchor:Anchor;camera:Camera;auto:boolean;board:number;restore:boolean;
    label:string;close:()=>void;children:Snippet<[{
      onpointerdown:(e:PointerEvent)=>void;onpointermove:(e:PointerEvent)=>void;onpointerup:(e:PointerEvent)=>void;
      onpointercancel:(e:PointerEvent)=>void;onlostpointercapture:(e:PointerEvent)=>void;onkeydown:(e:KeyboardEvent)=>void
    }]>}=$props();
  const clamp=(v:number,min:number,max:number)=>Math.max(min,Math.min(max,v));
  let viewport=$state({w:innerWidth,h:innerHeight});
  const width=$derived(Math.min(448,viewport.w-28)),height=$derived(Math.min(500,viewport.h-42));
  const birth=untrack(()=>({...camera}));
  const point=untrack(()=>({...anchor}));
  const place=(c:Camera,at:Anchor)=>({
    x:c.x+clamp(at.x+(at.x+width+30<=viewport.w?18:-width-18),12,viewport.w-width-12)/c.zoom,
    y:c.y+clamp(at.y-height*.4,12,viewport.h-height-12)/c.zoom,
    scale:1/c.zoom
  });
  const key=untrack(()=>'miles-write-assistant-frame-'+board);
  function saved(){
    try{
      const p=JSON.parse(localStorage.getItem(key)??'null');
      if(p && [p.x,p.y,p.scale].every(Number.isFinite) && p.scale>0 && p.scale<=64)return {x:p.x as number,y:p.y as number,scale:p.scale as number};
    }catch{}
    return place(birth,point);
  }
  let frame=$state(untrack(saved)),dialog:HTMLDialogElement;
  const scale=$derived(frame.scale*camera.zoom),left=$derived((frame.x-camera.x)*camera.zoom),top=$derived((frame.y-camera.y)*camera.zoom);
  function remember(){try{localStorage.setItem(key,JSON.stringify(frame));}catch{}}
  export function recall(at:Anchor){
    if(left<0 || top<0 || left+width*scale>viewport.w || top+height*scale>viewport.h){frame=place(camera,at);remember();}
    dialog?.querySelector<HTMLElement>('.move-chat')?.focus({preventScroll:true});
  }
  type Contact={id:number;x:number;y:number;mode:'move'|'scale';frame:typeof frame;zoom:number};
  let drag:Contact|undefined;
  function dragStart(e:PointerEvent,mode:Contact['mode']){
    if(!e.isPrimary || e.button!==0)return;
    const el=e.currentTarget as HTMLElement;el.setPointerCapture(e.pointerId);
    drag={id:e.pointerId,x:e.clientX,y:e.clientY,mode,frame:{...frame},zoom:camera.zoom};
  }
  function move(e:PointerEvent){
    if(!drag || drag.id!==e.pointerId || pinch)return;
    const dx=(e.clientX-drag.x)/drag.zoom,dy=(e.clientY-drag.y)/drag.zoom;
    if(drag.mode==='move')frame={...drag.frame,x:drag.frame.x+dx,y:drag.frame.y+dy};
    else frame={...drag.frame,scale:clamp(drag.frame.scale+(dx*width+dy*height)/(width*width+height*height),.42/camera.zoom,3/camera.zoom)};
  }
  function end(e:PointerEvent){if(drag?.id===e.pointerId){drag=undefined;remember();}}
  let pinch:{distance:number;u:number;v:number;scale:number}|undefined;
  function fingers(e:TouchEvent){
    if(e.touches.length!==2){if(pinch){pinch=undefined;remember();}return;}
    const [a,b]=e.touches;
    if(!dialog.contains(a.target as Node) || !dialog.contains(b.target as Node))return;
    const x=(a.clientX+b.clientX)/2,y=(a.clientY+b.clientY)/2,distance=Math.max(1,Math.hypot(a.clientX-b.clientX,a.clientY-b.clientY));
    if(e.cancelable)e.preventDefault();drag=undefined;
    if(!pinch)pinch={distance,u:(x-left)/scale,v:(y-top)/scale,scale};
    const zoom=clamp(pinch.scale*distance/pinch.distance,.42,3);
    frame={x:camera.x+(x-pinch.u*zoom)/camera.zoom,y:camera.y+(y-pinch.v*zoom)/camera.zoom,scale:zoom/camera.zoom};
  }
  function keys(e:KeyboardEvent,mode:Contact['mode']){
    const dx=Number(e.key==='ArrowRight')-Number(e.key==='ArrowLeft'),dy=Number(e.key==='ArrowDown')-Number(e.key==='ArrowUp');
    if(!dx && !dy)return;
    e.preventDefault();const step=(e.shiftKey?32:8)/camera.zoom;
    if(mode==='move')frame={...frame,x:frame.x+dx*step,y:frame.y+dy*step};
    else frame={...frame,scale:clamp(scale*(dx+dy>0?1.12:1/1.12),.42,3)/camera.zoom};
    remember();
  }
  let stage=$state<'flower'|'outline'|'details'|'ready'>(untrack(()=>matchMedia('(prefers-reduced-motion: reduce)').matches?'ready':auto?'flower':'outline'));
  onMount(()=>{
    const resize=()=>{viewport={w:window.visualViewport?.width??innerWidth,h:window.visualViewport?.height??innerHeight};};
    resize();
    const controller=new AbortController(),opts={signal:controller.signal};
    for(const event of ['touchstart','touchmove','touchend','touchcancel'] as const)
      dialog.addEventListener(event,fingers,{...opts,passive:false});
    window.visualViewport?.addEventListener('resize',resize,opts);
    if(!restore)recall(point);
    window.addEventListener('keydown',e=>{
      if(e.key==='Escape' && !e.defaultPrevented && e.target===document.body)close();
    },opts);
    const reduced=matchMedia('(prefers-reduced-motion: reduce)');
    reduced.addEventListener('change',()=>{if(reduced.matches)stage='ready';},opts);
    return ()=>controller.abort();
  });
</script>
{#if stage==='flower'}
  <div class="burst" style:left={((point.x/birth.zoom+birth.x-camera.x)*camera.zoom)+'px'} style:top={((point.y/birth.zoom+birth.y-camera.y)*camera.zoom)+'px'} onanimationend={()=>stage='outline'} aria-hidden="true"><AssistantMark scatter/></div>
{/if}
<dialog open bind:this={dialog} class="assistant-frame" data-stage={stage} aria-label={label}
  onkeydown={e=>{if(e.key==='Escape' && !e.isComposing){e.preventDefault();close();}}}
  style:width={width+'px'} style:height={height+'px'} style:transform={'translate3d('+left+'px,'+top+'px,0) scale('+scale+')'}>
  {#if stage==='outline' || stage==='details'}
    <svg class="skeleton" aria-hidden="true" width="100%" height="100%">
      <rect class="trace" x="1" y="1" width={width-2} height={height-2} rx="24" pathLength="1" onanimationend={()=>{if(stage==='outline')stage='details';}}/>
      {#if stage==='details'}
        <path class="detail" pathLength="1" d={'M16 56H'+(width-16)+' M18 '+(height-58)+'H'+(width-18)} onanimationend={()=>stage='ready'}/>
      {/if}
    </svg>
  {/if}
  <div class="card" class:ready={stage==='ready'}>
    <div class="lens menu-skin material" data-card use:glass aria-hidden="true"></div>
    {@render children({onpointerdown:e=>dragStart(e,'move'),onpointermove:move,onpointerup:end,onpointercancel:end,onlostpointercapture:end,onkeydown:e=>keys(e,'move')})}
  </div>
  <button type="button" class="scale-chat" title="拖动缩放聊天框，方向键可微调" aria-label="缩放聊天框"
    onpointerdown={e=>dragStart(e,'scale')} onpointermove={move} onpointerup={end} onpointercancel={end}
    onlostpointercapture={end} onkeydown={e=>keys(e,'scale')}><svg aria-hidden="true" viewBox="0 0 20 20"><path d="M5 15 15 5m-5 10 5-5"/></svg></button>
</dialog>

<style>
  dialog{position:absolute;inset:0 auto auto 0;z-index:3;margin:0;padding:0;border:0;max-width:none;max-height:none;overflow:visible;border-radius:24px;background:transparent;color:#302e2b;font:inherit;transform-origin:0 0}
  .card{position:absolute;inset:0;display:flex;flex-direction:column;isolation:isolate;border-radius:24px;overflow:hidden;opacity:0;pointer-events:none}
  .card.ready{opacity:1;pointer-events:auto;animation:arrive .18s ease-out both}
  .lens{inset:0;width:100%;height:100%;opacity:1;border-radius:inherit}
  .card::before{content:'';position:absolute;inset:0;z-index:-1;border-radius:inherit;background:linear-gradient(145deg,#fffdf6c9,#f7f6f2ce)}
  .skeleton{position:absolute;inset:0;fill:none;stroke:#526273;stroke-width:1.4;pointer-events:none}
  .trace,.detail{stroke-dasharray:1;stroke-dashoffset:1;animation:draw .32s ease-out forwards}.detail{animation-duration:.19s;stroke:#83909d}
  .burst{position:absolute;z-index:2;width:50px;height:50px;transform:translate(-50%,-50%);pointer-events:none;color:#493e39}
  .scale-chat{position:absolute;right:2px;bottom:1px;min-width:24px;width:24px;height:24px;border-radius:6px 6px 20px 6px;touch-action:none;cursor:nwse-resize;color:#69737d}
  dialog:not([data-stage=ready]) .scale-chat{visibility:hidden}
  .scale-chat svg{width:13px;height:13px;fill:none;stroke:currentColor;stroke-width:1.4}
  @keyframes draw{to{stroke-dashoffset:0}}@keyframes arrive{from{opacity:0}}
  @media(prefers-reduced-motion:reduce){.card.ready{animation:none}}
</style>
