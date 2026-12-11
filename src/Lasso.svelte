<script lang="ts">
  import {tr} from './i18n';
  import type {Box,Camera} from './ink';
  import type {InkTransform,Position} from './lasso';
  import {glass} from './glass';
  import Icon from './Icon.svelte';

  let {camera,box,count,grouped,select,clear,transform,group,navigate,wheel}:{
    camera:Camera;
    box?:Box;
    count:number;
    grouped:boolean;
    select:(points:Position[])=>void;
    clear:()=>void;
    transform:(value:InkTransform|null,commit?:boolean)=>void;
    group:()=>void;
    navigate:(before:Position,after:Position,ratio:number)=>void;
    wheel:(event:WheelEvent)=>void;
  }=$props();
  let stage:HTMLElement;
  let line=$state.raw<Position[]>([]);
  type Gesture = {id:number;mode:'trace'|'move'|'scale';start:Position;box?:Box};
  let gesture:Gesture|undefined;
  const fingers=new Map<number,Position>();
  let frame=0, last:Position|undefined;
  const screen=(p:Position)=>({x:(p.x-camera.x)*camera.zoom,y:(p.y-camera.y)*camera.zoom});
  const topLeft=$derived(box?screen(box):undefined);
  const bottomRight=$derived(box?screen({x:box.right,y:box.bottom}):undefined);
  const path=$derived(line.map(p=>{const at=screen(p);return at.x+','+at.y;}).join(' '));

  function local(e:PointerEvent){
    const rect=stage.getBoundingClientRect();
    return {x:e.clientX-rect.left,y:e.clientY-rect.top};
  }
  function world(p:Position){return {x:camera.x+p.x/camera.zoom,y:camera.y+p.y/camera.zoom};}
  function pairing(){
    if(fingers.size!==2)return;
    const [a,b]=[...fingers.values()];
    return {pos:{x:(a.x+b.x)/2,y:(a.y+b.y)/2},distance:Math.hypot(a.x-b.x,a.y-b.y)};
  }
  function begin(event:PointerEvent){
    if(event.button!==0)return;
    const target=event.target;
    if(!(target instanceof Element) || target.closest('.lasso-actions'))return;
    const pt=local(event);
    if(event.pointerType==='touch')fingers.set(event.pointerId,pt);
    stage.setPointerCapture(event.pointerId);
    if(fingers.size>1){cancel();return;}
    if(gesture)return;
    const mode=target.closest('.lasso-handle')?'scale':target.closest('.lasso-box')?'move':'trace';
    gesture={id:event.pointerId,mode,start:world(pt),box};
    if(mode==='trace'){clear();line=[gesture.start];}
  }
  function trace(at:Position){
    const prev=line.at(-1);
    if(prev && Math.hypot(at.x-prev.x,at.y-prev.y)<2/camera.zoom)return;
    if(line.length>=768)line=line.filter((_,i)=>i%2===0);
    line=[...line,at];
  }
  function update(at:Position,commit=false){
    if(!gesture?.box)return;
    const {start,box,mode}=gesture;
    const x=at.x-start.x,y=at.y-start.y;
    const w=box.right-box.x,h=box.bottom-box.y;
    const scale=mode==='scale'?Math.max(.1,Math.min(10,1+(x*w+y*h)/(w*w+h*h))):1;
    transform({x:mode==='move'?x:0,y:mode==='move'?y:0,scale,anchor:box},commit);
  }
  function move(event:PointerEvent){
    const pt=local(event);
    const pair=pairing();
    if(fingers.has(event.pointerId))fingers.set(event.pointerId,pt);
    const next=pairing();
    if(pair && next && pair.distance>0){navigate(pair.pos,next.pos,next.distance/pair.distance);return;}
    if(gesture?.id!==event.pointerId)return;
    if(gesture.mode==='trace'){trace(world(pt));return;}
    last=world(pt);
    if(!frame)frame=requestAnimationFrame(()=>{
      frame=0;
      if(last)update(last);
    });
  }
  function cancel(){
    cancelAnimationFrame(frame);frame=0;last=undefined;
    if(gesture && gesture.mode!=='trace')transform(null);
    gesture=undefined;line=[];
  }
  function end(event:PointerEvent){
    fingers.delete(event.pointerId);
    if(gesture?.id!==event.pointerId)return;
    if(event.type==='pointerup'){
      if(gesture.mode==='trace'){trace(world(local(event)));select(line);}
      else update(world(local(event)),true);
    }
    cancel();
  }
  function nudge(e:KeyboardEvent){
    if(e.key==='Escape'){e.stopPropagation();clear();return;}
    if(!box || !(e.target instanceof Element))return;
    const directions:Record<string,[number,number]>={ArrowLeft:[-1,0],ArrowRight:[1,0],ArrowUp:[0,-1],ArrowDown:[0,1]};
    const delta=directions[e.key];
    if(!delta)return;
    e.preventDefault();e.stopPropagation();
    const handle=e.target.closest('.lasso-handle');
    const step=(e.shiftKey?12:2)/camera.zoom;
    transform({x:handle?0:delta[0]*step,y:handle?0:delta[1]*step,
      scale:handle?1+(delta[0]+delta[1])*.1:1,anchor:box},true);
  }
  $effect(()=>()=>cancel());
</script>

<div class="lasso-stage" role="group" aria-label={tr('套索选区')} bind:this={stage}
  onpointerdown={begin} onpointermove={move} onpointerup={end} onpointercancel={end}
  onlostpointercapture={end} onwheel={wheel}>
  {#if path}
    <svg class="lasso-trace" aria-hidden="true"><polygon points={path}/></svg>
  {/if}
  {#if topLeft && bottomRight}
    <div class="lasso-outline" style:left={topLeft.x+'px'} style:top={topLeft.y+'px'}
      style:width={bottomRight.x-topLeft.x+'px'} style:height={bottomRight.y-topLeft.y+'px'}>
      <button type="button" class="lasso-box" aria-label={tr('移动所选笔迹')} title={tr('移动所选笔迹')} onkeydown={nudge}></button>
      <button type="button" class="lasso-handle" aria-label={tr('缩放所选笔迹')} title={tr('缩放所选笔迹')} onkeydown={nudge}></button>
    </div>
    <div class="lasso-actions material" role="group" aria-label={tr('所选笔迹操作')} use:glass>
      <span class="lasso-count" aria-live="polite">{tr('已选 {0} 笔',count)}</span>
      <button type="button" disabled={count<2 && !grouped} onclick={group}>{tr(grouped?'取消分组':'分组')}</button>
      <button type="button" aria-label={tr('清除套索选区')} title={tr('清除套索选区')} onclick={clear}><Icon name="close"/></button>
    </div>
  {/if}
</div>

<style>
  .lasso-stage{position:absolute;inset:0;z-index:1;touch-action:none;cursor:crosshair;user-select:none}
  .lasso-trace{position:absolute;inset:0;width:100%;height:100%;pointer-events:none}
  .lasso-trace polygon{fill:#518cf71c;stroke:var(--lasso-accent,#2766c8);stroke-width:1.6;stroke-linecap:round;stroke-linejoin:round;stroke-dasharray:5 4}
  .lasso-outline{position:absolute;pointer-events:none;color:var(--lasso-accent,#2766c8)}
  .lasso-box{position:absolute;inset:-4px;width:calc(100% + 8px);height:calc(100% + 8px);min-width:0;
    border:1.5px dashed currentColor;border-radius:5px;color:inherit;pointer-events:auto;cursor:grab;touch-action:none}
  .lasso-box:active{cursor:grabbing}
  .lasso-handle{position:absolute;right:-22px;bottom:-22px;width:40px;height:40px;
    display:grid;place-items:center;color:inherit;cursor:nwse-resize;pointer-events:auto;touch-action:none}
  .lasso-handle::after{content:'';width:12px;height:12px;border-radius:50%;border:2px solid currentColor;background:#fff}
  .lasso-actions{position:absolute;z-index:2;bottom:max(16px,env(safe-area-inset-bottom));left:50%;transform:translateX(-50%);
    display:flex;align-items:center;gap:8px;padding:2px 4px 2px 12px;white-space:nowrap;cursor:default}
  .lasso-actions button{width:auto;min-width:40px;height:40px;padding:0 7px}
  .lasso-count{font-size:.82rem}
  @media(max-width:620px){.lasso-actions{bottom:calc(max(16px,env(safe-area-inset-bottom)) + 54px)}}
</style>
