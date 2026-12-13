<script lang="ts">
  import { powerSaving } from '../app/power';
  import { onMount } from 'svelte';
  import { drawTrack } from '../vendor/liquid-glass/controls/glass/draw';
  import { PRESS, pressedLens, saturate, sliderOptics, stepSpring } from '../vendor/liquid-glass/controls/glass/physics';
  import type { GlassViewHandle, GlassViewSpec } from '../vendor/liquid-glass/controls/glass/runtime';

  let {label,min,max,step=1,value=$bindable(),onchange,oncommit}:{label:string;min:number;max:number;step?:number;value:number;onchange:()=>void;oncommit:()=>void}=$props();
  let canvas=$state<HTMLCanvasElement>()!, width=$state(0), pressed=$state(false), ready=$state(false);
  let handle:GlassViewHandle|undefined;
  const fraction=$derived((value-min)/(max-min));
  const unit=12/32, margin=80, top=80;
  const position={x:0,v:0},pressure={x:0,v:0};
  let stretch=0;
  const optics={...sliderOptics,refraction:37,dispersion:.12,rimIntensity:.55,magnification:0};
  function lensAt(length:number){
    const lens=pressedLens(pressure.x,{w:132,h:68},{w:245,h:120},1,optics);
    const pc=saturate(pressure.x),inset=lens.hx*(1-.44*pc);
    const x=Math.min(length-inset,Math.max(inset,position.x*length-22*pc));
    return {lens,x};
  }
  let pointer:number|undefined;
  let drag:{x:number;start:number;width:number}|undefined;
  function setFraction(f:number){
    const raw=min+saturate(f)*(max-min);
    const next=Number(Math.min(max,Math.max(min,min+Math.round((raw-min)/step)*step)).toFixed(6));
    if(next!==value){value=next;onchange();}
  }
  function inputValue(input:HTMLInputElement){
    // Touch browsers can also move the native thumb during a glass drag.
    if(drag){input.value=String(value);return;}
    value=input.valueAsNumber;onchange();
  }
  function down(e:PointerEvent){
    if(e.button!==0 || pointer!==undefined)return;
    const input=e.currentTarget as HTMLInputElement;
    pointer=e.pointerId;
    input.setPointerCapture(pointer);
    if(!ready && !powerSaving)return;
    const box=input.getBoundingClientRect();
    if(!box.width)return;
    const local=e.clientX-box.left;
    if(powerSaving){
      // WebKit may stop updating the native thumb while the pointer is
      // captured. Keep using the range input for keyboard and accessibility.
      const start=local/box.width;
      drag={x:e.clientX,start,width:box.width};
      input.focus({preventScroll:true});e.preventDefault();
      setFraction(start);
      return;
    }
    const {lens,x}=lensAt(box.width/unit);
    let start=fraction;
    if(Math.abs(local/unit-x)>lens.hx+8){start=local/box.width;setFraction(start);}
    drag={x:e.clientX,start,width:box.width};
    pressed=true;input.focus({preventScroll:true});e.preventDefault();
  }
  function move(e:PointerEvent){
    if(drag && pointer===e.pointerId)setFraction(drag.start+(e.clientX-drag.x)/drag.width);
  }
  function end(e:PointerEvent){
    if(pointer!==e.pointerId)return;
    if(e.type==='pointerup')move(e);
    pointer=undefined;drag=undefined;pressed=false;
    oncommit();
  }
  function key(e:KeyboardEvent){
    if(e.key==='Enter'){e.preventDefault();oncommit();}
  }
  function spec():GlassViewSpec {
    return {width:width+2*margin*unit,height:300*unit,unit,cursorLight:true,
      step(dt,reduced){
        const target=pressed?1:0;
        if(reduced){position.x=fraction;position.v=0;pressure.x=target;pressure.v=0;stretch=0;return false;}
        const moving=stepSpring(position,fraction,30,1,dt);
        const pressing=stepSpring(pressure,target,PRESS.omega,PRESS.zeta,dt);
        const speed=position.v*width/unit;
        stretch+=(Math.max(-.04,Math.min(.04,speed*.00009))-stretch)*Math.min(1,dt*18);
        return moving || pressing || Math.abs(stretch)>.0001;
      },
      draw(bg,_fg,tokens){
        const length=width/unit;
        drawTrack(bg,{x:margin*unit,y:top*unit,length:width,height:12,fillEnd:margin*unit+position.x*width,track:tokens.track,accent:tokens.accent});
        const {lens,x}=lensAt(length);
        return {...lens,x:margin+x,y:top,stretchX:1+Math.abs(stretch),stretchY:1-Math.abs(stretch)*.45,
          shiftX:stretch*-60,frostCenter:'#ffffff',frostEdge:'#e9ebef'};
      }
    };
  }
  onMount(()=>{
    if(powerSaving)return;
    let disposed=false;
    const unavailable=()=>{ready=false;};
    canvas.addEventListener('glassunavailable',unavailable);
    position.x=fraction;
    void import('../vendor/liquid-glass/controls/glass/runtime').then(async ({getGlassRuntime})=>{
      if(disposed)return;
      const view=await (await getGlassRuntime()).createView(canvas,spec);
      if(disposed){view.dispose();return;}
      handle=view;
      ready=true;
    }).catch(()=>{});
    return ()=>{disposed=true;canvas.removeEventListener('glassunavailable',unavailable);handle?.dispose();};
  });
  $effect(()=>{void fraction;void width;void pressed;handle?.invalidate();});
</script>
<div class="glass-slider" class:ready bind:clientWidth={width}>
  {#if !powerSaving}<canvas bind:this={canvas} aria-hidden="true"></canvas>{/if}
  <input type="range" aria-label={label} {min} {max} {step} {value} oninput={e=>inputValue(e.currentTarget)}
    onpointerdown={down} onpointermove={move} onpointerup={end} onpointercancel={end} onlostpointercapture={end} onkeydown={key}/>
</div>
