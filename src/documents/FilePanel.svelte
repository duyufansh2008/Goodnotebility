<script lang="ts">
  import {tr} from '../locales/i18n';
  import PdfModes from './PdfModes.svelte';
  import type { DocumentItem,PdfMode } from './documents';
  import GlassMenu from '../components/GlassMenu.svelte';
  import Icon from '../components/Icon.svelte';
  let {docs,busy,choose,save,saveBoard,visit,layout,trigger,close,open,selected=$bindable()}:{layout:(doc:DocumentItem,mode:PdfMode)=>void;docs:DocumentItem[];busy:boolean;choose:()=>void;save:(item:DocumentItem)=>void;saveBoard:()=>void;visit:(doc:DocumentItem)=>void;trigger:HTMLButtonElement;close:()=>void;selected:string;open:boolean}=$props();
  let exportError=$state('');
  async function exportSheet(doc:DocumentItem){
    try{exportError='';await (await import('../assistant/assistant-xlsx')).saveWorkbook(doc.name,doc.rows!);}
    catch{exportError=tr("Excel 下载失败，请重试");}
  }
  const pdfs=$derived(docs.filter(d=>d.kind==='pdf'));
  const pdf=$derived(pdfs.find(d=>d.id===selected) ?? pdfs.at(-1));
</script>
<GlassMenu id="file-panel" {trigger} {close} {open}>
  {#if exportError}<p role="alert">{exportError}</p>{/if}
  {#if docs.length}
    <div class="file-library" role="group" aria-label={tr("已导入的文档")}>
      {#each docs as d (d.id)}
        <button class="file-action" role="menuitem" onclick={()=>visit(d)} title={d.name}>
          <Icon name={d.kind==='image'?'photo':'file'}/><span class="doc-name">{d.name}</span>
        </button>
        {#if d.kind==='sheet'}<button class="file-action" role="menuitem" onclick={()=>exportSheet(d)} aria-label={tr("下载 ")+d.name}><Icon name="download"/>{tr("下载 Excel")}</button>{/if}
      {/each}
    </div>
  {/if}
  <button role="menuitem" class="file-action" onclick={choose} disabled={busy}><Icon name="upload"/>{tr("导入本机文件")}</button>
  {#if pdf}
    <div class="file-group">
      {#if pdfs.length>1}
        <select aria-label={tr("选择原 PDF")} value={pdf.id} onchange={e=>selected=e.currentTarget.value}>
          {#each pdfs as d}<option value={d.id}>{d.name}</option>{/each}
        </select>
      {:else}<span class="filename" title={pdf.name}>{pdf.name}</span>{/if}
      <PdfModes doc={pdf} choose={mode=>layout(pdf,mode)}/>
      <button role="menuitem" class="file-action" onclick={()=>save(pdf)} disabled={busy}><Icon name="download"/>{tr("导出批注 PDF")}</button>
    </div>
  {/if}
  <button role="menuitem" class="file-action" onclick={saveBoard} disabled={busy}><Icon name="download"/>{tr("导出整个画布")}</button>
</GlassMenu>
