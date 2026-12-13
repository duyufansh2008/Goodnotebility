<script lang="ts">
  import type {DocumentItem,PdfMode} from './documents';
  import {tr} from '../locales/i18n';
  let {doc,choose}:{doc:DocumentItem;choose:(mode:PdfMode)=>void}=$props();
  const modes=[['single','单页'],['double','双页'],['flip','翻页']] as const;
</script>
<div class="pdf-modes" role="group" aria-label={tr('PDF 显示方式')}>
  {#each modes as [mode,label]}
    <button type="button" aria-pressed={(doc.pdfMode??'single')===mode} onclick={()=>choose(mode)}>{tr(label)}</button>
  {/each}
</div>
<style>
  .pdf-modes{display:flex;padding:3px;background:#8292aa21;border-radius:20px;gap:2px}
  .pdf-modes button{flex:1;white-space:nowrap;width:auto;height:35px;padding:0 11px;font-size:13px;font-weight:500}
  button[aria-pressed=true]{background:#fff;color:#164f98;box-shadow:0 1px 5px #0a315423;font-weight:650}
  :global(.file-group) .pdf-modes{margin:6px 5px}
  @media(max-width:420px){.pdf-modes button{padding:0 7px}}
</style>
