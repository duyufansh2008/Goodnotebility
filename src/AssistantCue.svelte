<script lang="ts">
  import {glass} from './glass';
  import type {InkCue} from './ai-gesture';
  import AssistantMark from './AssistantMark.svelte';
  let {cue}:{cue:InkCue}=$props();
</script>
<div class="summon" style:left={cue.x+'px'} style:top={cue.y+'px'} aria-hidden="true">
  <svg class="trace" width={cue.size} height={cue.size}><polyline points={cue.trace} fill="none" stroke={cue.color} stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>
  <div class="orb material" use:glass><span class="claw"><AssistantMark/></span><span class="flower"><AssistantMark flower/></span></div>
</div>
<div class="hold-label" role="status" style:left={'clamp(110px,'+cue.x+'px,calc(100% - 110px))'} style:top={(cue.y>innerHeight-90?cue.y-68:cue.y+34)+'px'}>继续按住，将当前画面发至 totokens.cc</div>
<style>
  .summon,.hold-label{position:fixed;pointer-events:none;z-index:5}
  .trace,.orb{position:absolute;transform:translate(-50%,-50%)}
  .trace{animation:dissolve .35s ease-out both}
  .orb{width:50px;height:50px;border-radius:50%;animation:appear .3s ease-out both;color:#343a3b}
  .orb span{position:absolute;inset:5px}.claw{animation:claw 1.15s both}.flower{animation:bloom 1.15s both}
  .hold-label{transform:translateX(-50%);white-space:nowrap;font-size:11px;font-weight:550;background:#fcfbf6f5;color:#49433e;padding:7px 11px;border-radius:20px;box-shadow:0 2px 9px #55433520}
  @keyframes dissolve{to{opacity:0;transform:translate(-50%,-50%) scale(.4)}}
  @keyframes appear{from{opacity:0;transform:translate(-50%,-50%) scale(.62)}}
  @keyframes claw{0%{opacity:0}24%,54%{opacity:1}82%,100%{opacity:0;transform:scale(.8)}}
  @keyframes bloom{0%,48%{opacity:0;transform:scale(.65) rotate(-24deg)}83%,100%{opacity:1;transform:none}}
  @media(prefers-reduced-motion:reduce){.trace{display:none}.orb,.claw,.flower{animation:none!important}.flower{display:none}}
</style>
