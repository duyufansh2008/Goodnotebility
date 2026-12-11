<script lang="ts">
  import renderMath from 'katex/contrib/auto-render';
  import 'katex/dist/katex.min.css';
  import {mathDelimiters, safeMath} from './math-syntax';
  let {text}:{text:string}=$props();
  function typeset(node:HTMLElement,value:string){
    function update(next:string){
      node.textContent=next;
      if(/[\\$]/.test(next))renderMath(node,{...safeMath,delimiters:mathDelimiters,throwOnError:false});
    }
    update(value);return {update};
  }
</script>
<span use:typeset={text}></span>
<style>
  span :global(.katex-display){max-width:100%;overflow-x:auto;overflow-y:hidden;padding:.2em 0;margin:.45em 0}
  span :global(.katex){white-space:nowrap}
</style>
