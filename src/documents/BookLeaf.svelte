<script lang="ts">
  import type {BookPage} from './epub';
  import {tr} from '../locales/i18n';
  import {leafHeight,leafWidth} from './book-spread';

  let {page,index,term,picture,title,noted}:{page?:BookPage;index:number;term:string;picture:(src:string)=>Promise<string|undefined>;title:string;noted:boolean}=$props();
  const text=$derived(page?.text??'');
  const src=$derived(page?.image?picture(page.image):undefined);
  const pieces=$derived(term?text.split(new RegExp('('+term.replace(/[.*+?^${}()|[\]\\]/g,'\\$&')+')','ig')):[text]);

  // Fit the original EPUB page boundaries once, independent of camera zoom.
  function fit(node:HTMLDivElement){
    let size=22;
    while(node.scrollHeight>node.clientHeight+1 && size>9)node.style.fontSize=(--size)+'px';
    if(node.scrollHeight>node.clientHeight+1){
      node.style.whiteSpace='normal';
      node.style.overflowWrap='anywhere';
    }
  }
</script>

<article style:width={leafWidth+'px'} style:height={leafHeight+'px'} data-page={index}>
  {#if page}
    <header>{title}</header>
    {#if src}
      {#await src then url}
        {#if url}<img src={url} alt={text} draggable="false"/>{:else}{text || tr('插图无法读取')}{/if}
      {:catch}{tr('插图无法读取')}{/await}
    {:else}
      <div class="prose" use:fit>{#each pieces as piece,i}{#if i%2}<mark>{piece}</mark>{:else}{piece}{/if}{/each}</div>
    {/if}
    <footer>{index}{#if noted}<span></span>{/if}</footer>
  {/if}
</article>
<style>
  article{position:relative;flex:none;overflow:hidden;color:#2a2823;background:#fffef9;font-family:'Songti SC','Noto Serif CJK SC',Georgia,serif}
  article:first-child{border-radius:7px 1px 1px 5px;background:linear-gradient(90deg,#fcfaf3,#fffefa 14%,#fffefa 89%,#f7f4ed 97%,#e0dacf 100%)}
  article:last-of-type{border-radius:1px 7px 5px 1px;background:linear-gradient(90deg,#ddd7c9,#f9f7f0 3%,#fffefa 11%,#fffefa 88%,#fcfaf3);border-left:1px solid #9e948373}
  header,footer{position:absolute;left:56px;right:56px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;font-size:15px;color:#817969;letter-spacing:.04em}
  header{top:32px;padding-bottom:12px;border-bottom:1px solid #82786435}
  article:last-of-type header{text-align:right}
  footer{bottom:24px;text-align:center;font-variant-numeric:tabular-nums}
  footer span{display:inline-block;width:8px;height:8px;background:#c37a27;border-radius:50%;margin-left:9px}
  .prose,img{position:absolute;inset:85px 55px 62px;width:calc(100% - 110px);height:calc(100% - 147px);object-fit:contain}
  .prose{font-size:22px;white-space:pre-line;line-height:1.55;overflow-wrap:anywhere;text-align:justify}
  mark{color:inherit;background:#ffe298;border-radius:3px}
</style>
