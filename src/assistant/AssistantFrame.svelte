<script lang="ts">
  import {tr} from '../locales/i18n';
  import {onMount,untrack,type Snippet} from 'svelte';
  import type {Camera} from '../ink/ink';
  import type {BoardChat} from './board-chat';
  import type {Anchor} from '../ink/ai-gesture';
  import AssistantMark from './AssistantMark.svelte';
  import {glass} from '../components/glass';

  let {object,origin,positionChat,panPaper,camera,auto,restore,label,close,children}:{object:BoardChat;origin:Anchor & {scale:number};
    positionChat:(object:BoardChat,commit:boolean)=>void;panPaper:(dx:number,dy:number)=>void;camera:Camera;auto:boolean;restore:boolean;
    label:string;close:()=>void;children:Snippet<[{
      onpointerdown:(e:PointerEvent)=>void;onpointermove:(e:PointerEvent)=>void;onpointerup:(e:PointerEvent)=>void;
      onpointercancel:(e:PointerEvent)=>void;onlostpointercapture:(e:PointerEvent)=>void;onkeydown:(e:KeyboardEvent)=>void
    }]>}=$props();
  const clamp=(v:number,min:number,max:number)=>Math.max(min,Math.min(max,v));
  let node:HTMLElement;
  const width=$derived(object.width),height=$derived(object.height);
  const screenScale=$derived(object.scale*camera.zoom);
  export function focusFrame(){node?.querySelector<HTMLElement>('.move-chat')?.focus({preventScroll:true});}
  type Contact={id:number;x:number;y:number;mode:'move'|'scale';frame:BoardChat;zoom:number;moved:boolean;capture:HTMLElement};
  let drag:Contact|undefined;
  function dragStart(e:PointerEvent,mode:Contact['mode']){
    if(!e.isPrimary || e.button!==0)return;
    const capture=e.currentTarget as HTMLElement;
    drag={id:e.pointerId,x:e.clientX,y:e.clientY,mode,frame:object,zoom:camera.zoom,moved:false,capture};
    if(mode==='scale' || !(e.target instanceof Element && e.target.closest('.header-actions')))
      capture.setPointerCapture(e.pointerId);
  }
  function move(e:PointerEvent){
    if(!drag || drag.id!==e.pointerId || pinch)return;
    const x=e.clientX-drag.x,y=e.clientY-drag.y;
    if(!drag.moved){
      if(Math.hypot(x,y)<5)return;
      drag.moved=true;
      drag.capture.setPointerCapture(e.pointerId);
    }
    const dx=x/drag.zoom,dy=y/drag.zoom;
    if(drag.mode==='move')positionChat({...drag.frame,x:drag.frame.x+dx,y:drag.frame.y+dy},false);
    else positionChat({...drag.frame,scale:clamp(drag.frame.scale+(dx*width+dy*height)/(width*width+height*height),.42/camera.zoom,3/camera.zoom)},false);
  }
  function end(e:PointerEvent){
    if(drag?.id!==e.pointerId)return;
    // Touch buttons transfer their implicit capture to the header once a drag starts.
    if(e.type==='lostpointercapture' && e.target!==drag.capture)return;
    if(drag.moved)positionChat(object,true);
    drag=undefined;
  }
  let pinch:{distance:number;u:number;v:number;scale:number}|undefined;
  let paperTouch:{id:number;x:number;y:number}|undefined;
  function fingers(e:TouchEvent){
    const hands=Array.from(e.touches).filter(t=>(t as Touch & {touchType?:string}).touchType!=='stylus');
    if(hands.length!==2){
      if(pinch){pinch=undefined;positionChat(object,true);}
      const t=hands[0];
      if(!t || t.identifier!==paperTouch?.id)paperTouch=undefined;
      if(e.type==='touchstart' && hands.length===1 && t.target instanceof Element &&
        !t.target.closest('header,button,a,input,textarea,select,.intelligent,.table-scroll')){
        const body=t.target.closest<HTMLElement>('.body');
        if(!body || body.scrollHeight<=body.clientHeight+1)paperTouch={id:t.identifier,x:t.clientX,y:t.clientY};
      }
      if(e.type==='touchmove' && paperTouch && t && e.cancelable){
        e.preventDefault();panPaper(paperTouch.x-t.clientX,paperTouch.y-t.clientY);
        paperTouch={id:t.identifier,x:t.clientX,y:t.clientY};
      }
      return;
    }
    paperTouch=undefined;
    const [a,b]=hands;
    if(!node.contains(a.target as Node) || !node.contains(b.target as Node))return;
    const x=(a.clientX+b.clientX)/2,y=(a.clientY+b.clientY)/2,distance=Math.max(1,Math.hypot(a.clientX-b.clientX,a.clientY-b.clientY));
    if(e.cancelable)e.preventDefault();drag=undefined;
    if(!pinch){
      const rect=node.getBoundingClientRect();
      pinch={distance,u:(x-rect.left)/screenScale,v:(y-rect.top)/screenScale,scale:screenScale};
    }
    const zoom=clamp(pinch.scale*distance/pinch.distance,.42,3);
    positionChat({...object,x:camera.x+(x-pinch.u*zoom)/camera.zoom,y:camera.y+(y-pinch.v*zoom)/camera.zoom,scale:zoom/camera.zoom},false);
  }
  function keys(e:KeyboardEvent,mode:Contact['mode']){
    const dx=Number(e.key==='ArrowRight')-Number(e.key==='ArrowLeft'),dy=Number(e.key==='ArrowDown')-Number(e.key==='ArrowUp');
    if(!dx && !dy)return;
    e.preventDefault();const step=(e.shiftKey?32:8)/camera.zoom;
    if(mode==='move')positionChat({...object,x:object.x+dx*step,y:object.y+dy*step},true);
    else positionChat({...object,scale:clamp(screenScale*(dx+dy>0?1.12:1/1.12),.42,3)/camera.zoom},true);
  }
  let stage=$state<'flower'|'outline'|'details'|'ready'>(untrack(()=>matchMedia('(prefers-reduced-motion: reduce)').matches?'ready':auto?'flower':'outline'));
  onMount(()=>{
    const controller=new AbortController(),opts={signal:controller.signal};
    for(const event of ['touchstart','touchmove','touchend','touchcancel'] as const)
      node.addEventListener(event,fingers,{...opts,passive:false});
    if(!restore)focusFrame();
    window.addEventListener('keydown',e=>{
      if(e.key==='Escape' && !e.defaultPrevented && !e.isComposing && (e.target===document.body || node.contains(e.target as Node))){e.preventDefault();close();}
    },opts);
    const reduced=matchMedia('(prefers-reduced-motion: reduce)');
    reduced.addEventListener('change',()=>{if(reduced.matches)stage='ready';},opts);
    return ()=>controller.abort();
  });
</script>
{#if stage==='flower'}
  <div class="burst" style:left={origin.x+'px'} style:top={origin.y+'px'} style:width={50*origin.scale+'px'} style:height={50*origin.scale+'px'} onanimationend={()=>stage='outline'} aria-hidden="true"><AssistantMark scatter/></div>
{/if}
<section bind:this={node} class="assistant-frame" data-stage={stage} aria-label={label}
  style:width={width+'px'} style:height={height+'px'} style:left={object.x+'px'} style:top={object.y+'px'} style:transform={'scale('+object.scale+')'}>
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
  <button type="button" class="scale-chat" title={tr("拖动缩放聊天框，方向键可微调")} aria-label={tr("缩放聊天框")}
    onpointerdown={e=>dragStart(e,'scale')} onpointermove={move} onpointerup={end} onpointercancel={end}
    onlostpointercapture={end} onkeydown={e=>keys(e,'scale')}><svg aria-hidden="true" viewBox="0 0 20 20"><path d="M5 15 15 5m-5 10 5-5"/></svg></button>
</section>

<style>
  .assistant-frame{position:absolute;pointer-events:auto;margin:0;padding:0;border:0;max-width:none;max-height:none;overflow:visible;border-radius:24px;background:transparent;color:var(--write-text,#302e2b);font:inherit;transform-origin:0 0}
  .card{position:absolute;inset:0;display:flex;flex-direction:column;isolation:isolate;border-radius:24px;overflow:hidden;opacity:0;pointer-events:none}
  .card.ready{opacity:1;pointer-events:auto;animation:arrive .18s ease-out both}
  .lens{inset:0;width:100%;height:100%;opacity:1;border-radius:inherit}
  .card::before{content:'';position:absolute;inset:0;z-index:-1;border-radius:inherit;background:var(--tutor-surface,linear-gradient(145deg,#fffdf6c9,#f7f6f2ce))}
  .skeleton{position:absolute;inset:0;fill:none;stroke:#526273;stroke-width:1.4;pointer-events:none}
  .trace,.detail{stroke-dasharray:1;stroke-dashoffset:1;animation:draw .32s ease-out forwards}.detail{animation-duration:.19s;stroke:#83909d}
  .burst{position:absolute;z-index:2;width:50px;height:50px;transform:translate(-50%,-50%);pointer-events:none;color:var(--tutor-action,#493e39)}
  .scale-chat{position:absolute;right:2px;bottom:1px;min-width:24px;width:24px;height:24px;border-radius:6px 6px 20px 6px;touch-action:none;cursor:nwse-resize;color:var(--write-muted,#69737d)}
  .assistant-frame:not([data-stage=ready]) .scale-chat{visibility:hidden}
  .scale-chat svg{width:13px;height:13px;fill:none;stroke:currentColor;stroke-width:1.4}
  @keyframes draw{to{stroke-dashoffset:0}}@keyframes arrive{from{opacity:0}}
  @media(prefers-reduced-motion:reduce){.card.ready{animation:none}}
</style>
