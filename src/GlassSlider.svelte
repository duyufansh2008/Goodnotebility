<script lang="ts">
  import { onMount } from 'svelte';
  import { drawTrack } from './vendor/liquid-glass/controls/glass/draw';
  import { PRESS, pressedLens, saturate, sliderOptics, stepSpring } from './vendor/liquid-glass/controls/glass/physics';
  import type { GlassViewHandle, GlassViewSpec } from './vendor/liquid-glass/controls/glass/runtime';

  let {label,min,max,step=1,value=$bindable(),onchange}:{label:string;min:number;max:number;step?:number;value:number;onchange:()=>void}=$props();
  let canvas:HTMLCanvasElement, width=$state(0), pressed=$state(false), ready=$state(false);
  let handle:GlassViewHandle|undefined;
  const fraction=$derived((value-min)/(max-min));
  const unit=12/32, margin=80, top=80;
  const position={x:0,v:0},pressure={x:0,v:0};
  let stretch=0;
  const optics={...sliderOptics,refraction:37,dispersion:.12,rimIntensity:.55,magnification:0};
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
        const lens=pressedLens(pressure.x,{w:132,h:68},{w:245,h:120},1,optics);
        const pc=saturate(pressure.x),inset=lens.hx*(1-.44*pc);
        const x=Math.min(length-inset,Math.max(inset,position.x*length-22*pc));
        return {...lens,x:margin+x,y:top,stretchX:1+Math.abs(stretch),stretchY:1-Math.abs(stretch)*.45,
          shiftX:stretch*-60,frostCenter:'#ffffff',frostEdge:'#e9ebef'};
      }
    };
  }
  onMount(()=>{
    let disposed=false;
    position.x=fraction;
    void import('./vendor/liquid-glass/controls/glass/runtime').then(async ({getGlassRuntime})=>{
      if(disposed)return;
      const view=await (await getGlassRuntime()).createView(canvas,spec);
      if(disposed){view.dispose();return;}
      handle=view;
      ready=true;
    }).catch(()=>{});
    return ()=>{disposed=true;handle?.dispose();};
  });
  $effect(()=>{void fraction;void width;void pressed;handle?.invalidate();});
</script>
<div class="glass-slider" class:ready bind:clientWidth={width}>
  <canvas bind:this={canvas} aria-hidden="true"></canvas>
  <input type="range" aria-label={label} {min} {max} {step} bind:value oninput={onchange}
    onpointerdown={e=>{pressed=true;e.currentTarget.setPointerCapture(e.pointerId);}} onlostpointercapture={()=>pressed=false}
    onpointerup={()=>pressed=false} onpointercancel={()=>pressed=false} onblur={()=>pressed=false}/>
</div>
