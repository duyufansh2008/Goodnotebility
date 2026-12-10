<script lang="ts">
  import type { DocumentItem } from './documents';
  import { glass } from './glass';
  import Icon from './Icon.svelte';
  let {docs,busy,choose,save}:{docs:DocumentItem[];busy:boolean;choose:()=>void;save:(type:'pdf'|'docx'|'annotated',item?:DocumentItem)=>void}=$props();
  const pdfs=$derived(docs.filter(d=>d.kind==='pdf'));
  let selected=$state('');
  const pdf=$derived(pdfs.find(d=>d.id===selected) ?? pdfs.at(-1));
</script>
<section id="file-panel" class="file-panel material" use:glass aria-label="本地文件">
  <button class="file-action" onclick={choose} disabled={busy}><Icon name="upload"/>导入本机文件</button>
  {#if pdf}
    <div class="file-group">
      {#if pdfs.length>1}
        <select aria-label="选择原 PDF" value={pdf.id} onchange={e=>selected=e.currentTarget.value}>
          {#each pdfs as d}<option value={d.id}>{d.name}</option>{/each}
        </select>
      {:else}<span class="filename" title={pdf.name}>{pdf.name}</span>{/if}
      <button class="file-action" onclick={()=>save('annotated',pdf)} disabled={busy}><Icon name="download"/>导出批注 PDF</button>
    </div>
  {/if}
  <div class="file-group">
    <span class="file-label">导出整个画布</span>
    <div class="format-buttons">
      <button aria-label="导出整个画布为 PDF" onclick={()=>save('pdf')} disabled={busy}>PDF</button>
      <button aria-label="导出整个画布为 Word" onclick={()=>save('docx')} disabled={busy}>Word</button>
    </div>
  </div>
</section>
