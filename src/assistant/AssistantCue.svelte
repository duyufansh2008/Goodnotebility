<script lang="ts">
  import {tr} from '../locales/i18n';
  import {glass} from '../components/glass';
  import type {InkCue} from '../ink/ai-gesture';
  import AssistantMark from './AssistantMark.svelte';
  let {cue}:{cue:InkCue}=$props();
</script>
<div class="summon" style:left={cue.x+'px'} style:top={cue.y+'px'} aria-hidden="true">
  <svg class="trace" width={cue.size} height={cue.size}><polyline points={cue.trace} fill="none" stroke={cue.color} stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>
  <div class="orb material" use:glass><span><AssistantMark/></span></div>
</div>
<div class="hold-label" role="status" style:left={'clamp(110px,'+cue.x+'px,calc(100% - 110px))'} style:top={(cue.y>innerHeight-90?cue.y-68:cue.y+34)+'px'}>{tr("继续按住，发送画布截图")}</div>
<style>
  .summon,.hold-label{position:fixed;pointer-events:none;z-index:5}
  .trace,.orb{position:absolute;transform:translate(-50%,-50%)}
  .trace{animation:dissolve .35s ease-out both}
  .orb{width:50px;height:50px;border-radius:50%;animation:appear .3s ease-out both;color:#343a3b}
  .orb span{position:absolute;inset:10px}
  .hold-label{transform:translateX(-50%);white-space:nowrap;font-size:11px;font-weight:550;background:#fcfbf6f5;color:#49433e;padding:7px 11px;border-radius:20px;box-shadow:0 2px 9px #55433520}
  @keyframes dissolve{to{opacity:0;transform:translate(-50%,-50%) scale(.4)}}
  @keyframes appear{from{opacity:0;transform:translate(-50%,-50%) scale(.62)}}
  @media(prefers-reduced-motion:reduce){.trace{display:none}.orb{animation:none}}
</style>
