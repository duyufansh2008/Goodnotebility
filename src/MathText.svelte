<script lang="ts">
  import katex from 'katex';
  import 'katex/dist/katex.min.css';
  import {safeMath} from './math-syntax';
  import {richBlocks,type Span} from './rich-text';
  let {text,links=true}:{text:string;links?:boolean}=$props();
  const blocks=$derived(richBlocks(text));
  function typeset(node:HTMLElement,math:NonNullable<Span['math']>){
    function update(value:typeof math){katex.render(value.tex,node,{...safeMath,displayMode:value.display,throwOnError:false});}
    update(math);return {update};
  }
</script>
{#snippet inline(spans:Span[])}
  {#each spans as span}
    {#snippet content()}
      {#if span.math}<span use:typeset={span.math}></span>
      {:else if span.code}<code>{span.text}</code>
      {:else}{span.text}{/if}
    {/snippet}
    {#snippet emphasis()}
      {#if span.italic}<em>{@render content()}</em>{:else}{@render content()}{/if}
    {/snippet}
    {#snippet weight()}
      {#if span.bold}<strong>{@render emphasis()}</strong>{:else}{@render emphasis()}{/if}
    {/snippet}
    {#if links && span.href}<a href={span.href} target="_blank" rel="noopener noreferrer" class:struck={span.strike}>{@render weight()}</a>
    {:else if span.strike}<del>{@render weight()}</del>{:else}{@render weight()}{/if}
  {/each}
{/snippet}
<div class="rich-text">
{#each blocks as b}
  {#if b.kind==='table'}
    <div class="table-scroll"><table><thead><tr>{#each b.rows[0] as cell,i}<th scope="col" style:text-align={b.align[i]??'left'}>{@render inline(cell)}</th>{/each}</tr></thead>
    <tbody>{#each b.rows.slice(1) as row}<tr>{#each row as cell,i}<td style:text-align={b.align[i]??'left'}>{@render inline(cell)}</td>{/each}</tr>{/each}</tbody></table></div>
  {:else if b.kind==='rule'}<hr/>
  {:else if b.heading}<svelte:element this={'h'+b.heading}>{@render inline(b.spans)}</svelte:element>
  {:else}<div class:quote={b.quote} class:codeblock={b.code} style:margin-left={Math.min(8,b.depth)*.7+'em'}>{@render inline(b.spans)}</div>{/if}
{/each}
</div>
<style>
  .rich-text{white-space:pre-wrap;min-width:0}
  .rich-text>*+*{margin-top:.45em}
  .rich-text :global(:is(h1,h2,h3,h4,h5,h6)){line-height:1.3;margin:.6em 0 .25em;font-size:1.14em}
  .rich-text :global(h1){font-size:1.32em}
  .rich-text :global(.katex-display){max-width:100%;overflow-x:auto;overflow-y:hidden;padding:.2em 0;margin:.35em 0}
  .rich-text :global(.katex){white-space:nowrap}
  .table-scroll,.codeblock{overflow:auto;max-width:100%}
  table{border-collapse:collapse;font-size:.95em;width:max-content;min-width:min(100%,14em);max-width:100%}
  th,td{padding:.32em .58em;border:1px solid #939ba760;overflow-wrap:anywhere;vertical-align:top}
  th,.codeblock,code{background:#717d8c12}th{font-weight:650}
  code{font-family:ui-monospace,monospace;font-size:.92em;border-radius:.2em}
  .codeblock{padding:.5em;border-radius:.4em}.codeblock code{background:none}
  a{color:#255b81;text-decoration:underline}.struck{text-decoration:line-through}
  .quote{border-left:2px solid #8794a6;padding-left:.6em}
</style>
