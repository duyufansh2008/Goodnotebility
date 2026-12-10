<script lang="ts">
  import { flushSync } from 'svelte';
  import { readClipboardPdf } from './pdf-clipboard';
  import type { DocumentItem } from './documents';
  import GlassMenu from './GlassMenu.svelte';
  import Icon from './Icon.svelte';
  let {docs,busy,choose,paste,save,saveBoard,visit,trigger,close,open,selected=$bindable()}:{docs:DocumentItem[];busy:boolean;choose:()=>void;paste:(f:File)=>void;save:(item:DocumentItem)=>void;saveBoard:()=>void;visit:(doc:DocumentItem)=>void;trigger:HTMLButtonElement;close:()=>void;selected:string;open:boolean}=$props();
  let exportError=$state('');
  async function exportSheet(doc:DocumentItem){
    try{exportError='';await (await import('./assistant-xlsx')).saveWorkbook(doc.name,doc.rows!);}
    catch{exportError='Excel 下载失败，请重试';}
  }
  const pdfs=$derived(docs.filter(d=>d.kind==='pdf'));
  const pdf=$derived(pdfs.find(d=>d.id===selected) ?? pdfs.at(-1));
  let nativePaste=$state(false),reading=$state(false),slot=$state<HTMLDivElement>();
  $effect(()=>{if(!open)nativePaste=false;});
  export function focusPaste(){
    flushSync(()=>nativePaste=true);
    slot?.focus({preventScroll:true});
  }
  async function pasteFromMenu(event:MouseEvent){
    const button=event.currentTarget as HTMLButtonElement;
    // Prefer the OS Paste menu when the browser filters PDF from asynchronous reads.
    if(typeof navigator.clipboard?.read==='function' && (typeof globalThis.ClipboardItem?.supports!=='function' ||
      ClipboardItem.supports('application/pdf') || ClipboardItem.supports('web application/pdf'))){
      reading=true;
      try{
        const file=await readClipboardPdf();
        if(!button.isConnected)return;
        if(file){paste(file);return;}
      }catch{/* The system paste gesture remains available if clipboard access was denied. */}
      finally{reading=false;}
    }
    if(button.isConnected)focusPaste();
  }
</script>
<GlassMenu id="file-panel" {trigger} {close} {open}>
  {#if exportError}<p role="alert">{exportError}</p>{/if}
  {#if docs.length}
    <div class="file-library" role="group" aria-label="已导入的文档">
      {#each docs as d (d.id)}
        <button class="file-action" role="menuitem" onclick={()=>visit(d)} title={d.name}>
          <Icon name={d.kind==='image'?'photo':'file'}/><span class="doc-name">{d.name}</span>
        </button>
        {#if d.kind==='sheet'}<button class="file-action" role="menuitem" onclick={()=>exportSheet(d)} aria-label={'下载 '+d.name}><Icon name="download"/>下载 Excel</button>{/if}
      {/each}
    </div>
  {/if}
  <button role="menuitem" class="file-action" onclick={choose} disabled={busy}><Icon name="upload"/>导入本机文件</button>
  {#if nativePaste}
    <div class="file-action paste-slot"><Icon name="paste"/>
      <!-- iPadOS offers file attachments in the system Paste menu for richly editable selections. -->
      <div bind:this={slot} data-pdf-paste contenteditable="true" role="textbox" tabindex="0" aria-label="在此粘贴 PDF"
        data-hint="长按此处粘贴 PDF" inputmode="none" spellcheck="false" onbeforeinput={e=>e.preventDefault()} ondrop={e=>e.preventDefault()}></div>
    </div>
  {:else}
    <button role="menuitem" class="file-action" onclick={pasteFromMenu} disabled={busy || reading}><Icon name="paste"/>粘贴 PDF</button>
  {/if}
  {#if pdf}
    <div class="file-group">
      {#if pdfs.length>1}
        <select aria-label="选择原 PDF" value={pdf.id} onchange={e=>selected=e.currentTarget.value}>
          {#each pdfs as d}<option value={d.id}>{d.name}</option>{/each}
        </select>
      {:else}<span class="filename" title={pdf.name}>{pdf.name}</span>{/if}
      <button role="menuitem" class="file-action" onclick={()=>save(pdf)} disabled={busy}><Icon name="download"/>导出批注 PDF</button>
    </div>
  {/if}
  <button role="menuitem" class="file-action" onclick={saveBoard} disabled={busy}><Icon name="download"/>导出整个画布</button>
</GlassMenu>
