<script lang="ts">
  import {tr} from '../locales/i18n';
  import {onMount} from 'svelte';
  let {field}:{field:()=>HTMLTextAreaElement}=$props();
  function apply(kind:'bold'|'italic'|'table'){
    const el=field();
    if(!el || el.disabled)return;
    const a=el.selectionStart,b=el.selectionEnd, selected=el.value.slice(a,b);
    const marker=kind==='bold'?'**':'*';
    if(kind!=='table' && a>=marker.length && el.value.slice(a-marker.length,a)===marker && el.value.slice(b,b+marker.length)===marker){
      el.setRangeText(selected,a-marker.length,b+marker.length,'select');
      el.dispatchEvent(new Event('input',{bubbles:true}));el.focus({preventScroll:true});return;
    }
    const table=(a && el.value[a-1]!=='\n'?'\n\n':'')+'| '+(selected || tr("列名"))+tr(" | 说明 |\n| --- | --- |\n| 内容 | 说明 |\n");
    const inner=selected || (kind==='bold'?tr("重点"):tr("文字"));
    const value=kind==='table'?table:marker+inner+marker;
    if(el.maxLength>=0 && el.value.length-b+a+value.length>el.maxLength)return;
    el.setRangeText(value,a,b,'end');
    const start=a+(kind==='table'?table.indexOf('| ')+2:marker.length);
    el.setSelectionRange(start,start+(kind==='table'?(selected || tr("列名")).length:inner.length));
    el.dispatchEvent(new Event('input',{bubbles:true}));el.focus({preventScroll:true});
  }
  onMount(()=>{
    const el=field();if(!el)return;
    function shortcut(e:KeyboardEvent){
      if(!(e.ctrlKey || e.metaKey) || e.isComposing || e.altKey || e.shiftKey)return;
      const key=e.key.toLowerCase();
      if(key==='b' || key==='i'){e.preventDefault();apply(key==='b'?'bold':'italic');}
    }
    el.addEventListener('keydown',shortcut);return ()=>el.removeEventListener('keydown',shortcut);
  });
</script>
<div class="formats" role="group" aria-label={tr("文字格式")}>
  <button type="button" title={tr("加粗")} aria-label={tr("加粗")} onpointerdown={e=>e.preventDefault()} onclick={()=>apply('bold')}><b>B</b></button>
  <button type="button" title={tr("斜体")} aria-label={tr("斜体")} onpointerdown={e=>e.preventDefault()} onclick={()=>apply('italic')}><i>I</i></button>
  <button type="button" title={tr("插入表格")} aria-label={tr("插入表格")} onpointerdown={e=>e.preventDefault()} onclick={()=>apply('table')}><svg aria-hidden="true" width="16" height="16" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-linejoin="round"><rect x="1.5" y="2" width="13" height="12" rx="2"/><path d="M2 6h12M2 10h12M7.5 6v8"/></svg></button>
</div>
<style>
  .formats{display:inline-flex;gap:1px;align-items:center;color:#495461}
  button{height:28px;min-width:30px;font-size:14px;border-radius:6px}
  i{font-family:Georgia,serif;font-weight:600}
</style>
