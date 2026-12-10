<script lang="ts">
  import renderMath from 'katex/contrib/auto-render';
  import 'katex/dist/katex.min.css';
  let {text}:{text:string}=$props();
  const delimiters=[
    {left:'$$',right:'$$',display:true},{left:'\\[',right:'\\]',display:true},
    {left:'\\(',right:'\\)',display:false},{left:'$',right:'$',display:false}
  ];
  function typeset(node:HTMLElement,value:string){
    function update(next:string){
      node.textContent=next;
      if(/[\\$]/.test(next))renderMath(node,{delimiters,trust:false,throwOnError:false,maxExpand:200,maxSize:16});
    }
    update(value);return {update};
  }
</script>
<span use:typeset={text}></span>
<style>
  span :global(.katex-display){max-width:100%;overflow-x:auto;overflow-y:hidden;padding:.2em 0;margin:.45em 0}
  span :global(.katex){white-space:nowrap}
</style>
