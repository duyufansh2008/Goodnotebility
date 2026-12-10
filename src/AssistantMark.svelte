<script lang="ts">
  let {flower=false,scatter=false}:{flower?:boolean;scatter?:boolean}=$props();
</script>
{#if flower}
  <svg aria-hidden="true" viewBox="0 0 48 48" fill="none" class:scatter>
    {#each [0,60,120,180,240,300] as angle}
      <g transform={'rotate('+angle+' 24 24)'}><path class="petal" d="M24 19.6 29.8 16.3V10.9C25.5 6.4 18.4 7.3 15.6 12c-1.6 2.8-1.7 5.7-.3 8.6l8.7 5" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"/></g>
    {/each}
  </svg>
{:else}
  <svg aria-hidden="true" viewBox="0 0 48 48" fill="none">
    <path d="M16 17 12 12m20 5 4-5" stroke="#bd4134" stroke-width="2.8" stroke-linecap="round"/>
    <path d="M14 29c-6 .4-9-4.4-9.6-8.5l5 1.7-.5-5.1c4 .8 7 4.2 7.3 7.4m17.8 4.5c6 .4 9-4.4 9.6-8.5l-5 1.7.5-5.1c-4 .8-7 4.2-7.3 7.4" fill="#e46650"/>
    <path d="M13 28c0-7.5 3.7-13 11-13s11 5.5 11 13c0 5.6-3.8 9-11 9s-11-3.4-11-9Z" fill="#db5746"/>
    <path d="m20.5 36-2 3m9-3 2 3" stroke="#bd4134" stroke-width="3.6" stroke-linecap="round"/>
    <g fill="#382d2d"><circle cx="19.7" cy="24.2" r="1.65"/><circle cx="28.3" cy="24.2" r="1.65"/></g>
  </svg>
{/if}
<style>
  svg{display:block;width:100%;height:100%;overflow:visible}
  .scatter .petal{animation:unfold .52s cubic-bezier(.22,.7,.25,1) both}
  @keyframes unfold{0%{opacity:1;transform:translateY(0)}65%{opacity:.85}100%{opacity:0;transform:translateY(-19px) rotate(-9deg);transform-origin:24px 24px}}
  @media(prefers-reduced-motion:reduce){.scatter .petal{animation:none;opacity:0}}
</style>
