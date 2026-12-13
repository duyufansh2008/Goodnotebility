<script lang="ts">
  import {tr} from '../locales/i18n';
  import remend from 'remend';
  import MathText from '../text/MathText.svelte';
  import {splitAnswer} from './intelligent-answer';
  import type {mountIntelligentView} from './intelligent-view';
  let {answer,streaming=false}:{answer:string;streaming?:boolean}=$props();
  let parts=$derived(splitAnswer(answer));
  let host=$state<HTMLElement>(),error=$state('');
  let view=$state.raw<ReturnType<typeof mountIntelligentView>>();
  $effect(()=>{
    const node=host;
    if(!node)return;
    let alive=true;
    let instance:ReturnType<typeof mountIntelligentView>|undefined;
    import('./intelligent-view').then(module=>{
      if(alive){instance=module.mountIntelligentView(node);view=instance;}
    }).catch(()=>{if(alive)error=tr("互动内容加载失败");});
    return ()=>{alive=false;instance?.destroy();view=undefined;};
  });
  $effect(()=>{if(view && parts.program)view.render(parts.program,streaming);});
</script>
{#if parts.text}<MathText text={streaming?remend(parts.text,{katex:false}):parts.text} links={false}/>{/if}
{#if parts.program}<div class="intelligent" bind:this={host}></div>{/if}
{#if error}<p role="status">{error}</p>{/if}
<style>
.intelligent{white-space:normal;min-width:0;max-width:100%;overflow:auto;margin-block:10px;touch-action:pan-y}
</style>
