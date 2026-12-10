<script lang="ts">
  import {flushSync,onDestroy} from 'svelte';
  import {blockBox,contains,resizeBlock,type Block} from './blocks';
  import {cellValue,isSheet,sheetCells,updatedSheet} from './sheet';
  import type {Rows} from './assistant-artifacts';
  import type {Camera} from './ink';
  import Icon from './Icon.svelte';
  let {block,camera,change,preview,editText,message,focusCanvas}:{
    block:Block;camera:Camera;change:(before:Block,after:Block|null)=>boolean;
    preview:(before:Block,after:Block|null)=>void;editText:()=>void;message:(s:string)=>void;focusCanvas:()=>void
  }=$props();
  let drag=$state.raw<{id:number;x:number;y:number;base:Block;w:number;h:number;value:Block}|null>(null);
  const view=$derived(drag?.value??block),box=$derived(blockBox(view));
  let row=$state(0),col=$state(0),page=$state(0);
  const cells=$derived(isSheet(block)?sheetCells(block):[]);
  const cell=$derived(cells.find(c=>c.row===row && c.col===col && c.page===page) ?? cells.find(c=>c.row===row && c.col===col) ?? cells[0]);
  let input=$state<HTMLTextAreaElement>(),draft=$state(''),original=$state.raw<Block|null>(null);
  function startCell(){
    if(!isSheet(block) || !cell || drag)return;
    const sheet=block;row=cell.row;col=cell.col;page=cell.page;
    flushSync(()=>{original=sheet;draft=String(sheet.rows[row][col]??'');});
    input?.focus({preventScroll:true});input?.select();
  }
  export function tap(x:number,y:number,edit:boolean){
    const hit=cells.find(c=>contains(c,x,y));
    if(!hit)return;
    row=hit.row;col=hit.col;page=hit.page;
    if(edit)startCell();
  }
  function writeRows(rows:Rows){
    if(!isSheet(block))return false;
    try{return change(block,updatedSheet(block,rows));}
    catch(e){message((e as Error).message);return false;}
  }
  export function finishCell(cancel=false){
    const start=original;
    if(!start)return true;
    original=null;
    if(cancel || !isSheet(start) || !isSheet(block) || !cell)return true;
    const before=start.rows[row]?.[col];
    if(String(before??'')===draft)return true;
    if(block!==start){message('表格已在其他窗口更新，请重新编辑这个单元格');return false;}
    const next=[...start.rows[row]];
    while(next.length<=col)next.push('');
    next[col]=cellValue(draft,before);
    return writeRows(start.rows.map((r,i)=>i===row?next:r));
  }
  export function edit(){
    if(isSheet(block))startCell();else editText();
  }
  function editRow(insert:boolean){
    if(!finishCell() || !isSheet(block) || !cell)return;
    const rows=[...block.rows],index=cell.row;
    if(insert){if(rows.length>=60)return;rows.splice(index+1,0,Array.from({length:Math.max(...rows.map(r=>r.length))},()=>''));}
    else{if(rows.length===1)return;rows.splice(index,1);}
    if(writeRows(rows)){
      row=insert?index+1:Math.min(index,rows.length-1);col=0;
      if(insert)startCell();else focusCanvas();
    }
  }
  function cellBlur(){
    queueMicrotask(()=>{if(original && document.activeElement!==input)finishCell();});
  }
  function cellKey(e:KeyboardEvent){
    if(e.isComposing || e.keyCode===229)return;
    if(e.key==='Escape'){e.preventDefault();e.stopPropagation();finishCell(true);focusCanvas();return;}
    if(e.key==='Tab' || (e.key==='Enter' && !e.shiftKey)){
      e.preventDefault();e.stopPropagation();
      const r=row,c=col;
      if(!finishCell() || !isSheet(block))return;
      if(e.key==='Tab'){
        const count=Math.max(...block.rows.map(r=>r.length)),i=r*count+c+(e.shiftKey?-1:1);
        if(i>=0 && i<block.rows.length*count){row=Math.floor(i/count);col=i%count;startCell();return;}
      }
      focusCanvas();
    }
  }
  function resize(k:number){
    const next=resizeBlock(block,k);
    if(next!==block)change(block,next);
  }
  function down(e:PointerEvent){
    if(e.button!==0 || drag)return;
    e.preventDefault();
    if(!finishCell())return;
    const b=blockBox(block);
    drag={id:e.pointerId,x:e.clientX,y:e.clientY,base:block,value:block,w:(b.right-b.x)*camera.zoom,h:(b.bottom-b.y)*camera.zoom};
    (e.currentTarget as HTMLElement).setPointerCapture(e.pointerId);
  }
  function move(e:PointerEvent){
    if(!drag || drag.id!==e.pointerId)return;
    const {base,w,h,x,y}=drag;
    const value=resizeBlock(base,1+((e.clientX-x)*w+(e.clientY-y)*h)/(w*w+h*h));
    drag={...drag,value};preview(base,value);
  }
  function end(e:PointerEvent){
    if(!drag || drag.id!==e.pointerId)return;
    if(e.type==='pointerup')move(e);
    const {base,value}=drag;drag=null;preview(base,null);
    if(e.type==='pointerup' && base!==value)change(base,value);
  }
  onDestroy(()=>{if(drag)preview(drag.base,null);});
</script>
<div class="block-outline" aria-hidden="true" style:left={(box.x-camera.x)*camera.zoom+'px'} style:top={(box.y-camera.y)*camera.zoom+'px'}
  style:width={(box.right-box.x)*camera.zoom+'px'} style:height={(box.bottom-box.y)*camera.zoom+'px'}></div>
<button class="handle" aria-label="拖动缩放所选块，方向键可微调" title="拖动缩放" style:left={(box.right-camera.x)*camera.zoom+'px'} style:top={(box.bottom-camera.y)*camera.zoom+'px'}
  onpointerdown={down} onpointermove={move} onpointerup={end} onpointercancel={end} onlostpointercapture={end}
  onkeydown={e=>{if(['ArrowUp','ArrowRight','ArrowDown','ArrowLeft'].includes(e.key)){e.preventDefault();resize(e.key==='ArrowUp'||e.key==='ArrowRight'?1.05:1/1.05);}}}></button>
{#if cell && !drag}
  <div class="cell" style:left={(cell.x-camera.x)*camera.zoom+'px'} style:top={(cell.y-camera.y)*camera.zoom+'px'} style:width={(cell.right-cell.x)*camera.zoom+'px'} style:height={(cell.bottom-cell.y)*camera.zoom+'px'}>
    {#if original}<textarea bind:this={input} bind:value={draft} aria-label={'编辑第 '+(row+1)+' 行第 '+(col+1)+' 列'} maxlength="240" spellcheck="false" onkeydown={cellKey} onblur={cellBlur}></textarea>{/if}
  </div>
{/if}
<div class="block-actions material" role="group" aria-label={isSheet(block)?'表格块操作':'文字块操作'}>
  <button onclick={edit} aria-label={isSheet(block)?'编辑单元格':'编辑文字块'} title="编辑"><Icon name="pencil"/></button>
  <button onclick={()=>resize(1/1.2)} aria-label="缩小所选块" title="缩小"><Icon name="minus"/></button>
  <button onclick={()=>resize(1.2)} aria-label="放大所选块" title="放大"><Icon name="plus"/></button>
  {#if isSheet(block)}
    <button class="row-action" disabled={block.rows.length>=60} onclick={()=>editRow(true)} aria-label="在当前行下方插入一行">添行</button>
    <button class="row-action" disabled={block.rows.length<=1} onclick={()=>editRow(false)} aria-label="删除当前行">删行</button>
  {/if}
  <button class="delete" onclick={()=>change(block,null)} aria-label="删除所选块" title="删除整块"><Icon name="trash"/></button>
</div>
<style>
  .block-outline,.cell{position:absolute;pointer-events:none;outline:1.5px solid #3369a3;outline-offset:1px}
  .block-outline{border-radius:2px}.cell{outline-offset:-1.5px;background:#3778b40e}
  .cell textarea{pointer-events:auto;width:100%;height:100%;min-width:48px;min-height:30px;padding:3px 6px;margin:0;border:0;background:white;outline:2px solid #3369a3;font:inherit;font-size:16px;resize:none;color:#182f43}
  .handle{position:absolute;width:34px;min-width:34px;height:34px;transform:translate(-50%,-50%);cursor:nwse-resize;touch-action:none;-webkit-user-select:none;user-select:none}
  .handle::after{content:'';width:11px;height:11px;background:white;border:2px solid #3369a3;border-radius:3px}
  .block-actions{position:absolute;z-index:2;bottom:max(16px,env(safe-area-inset-bottom));left:50%;transform:translateX(-50%);display:flex;align-items:center;padding:3px;background:#fffffff2}
  .block-actions .row-action{font-size:13px;font-weight:550}.delete{color:#a43d35}
  @media(max-width:620px){.block-actions{bottom:calc(max(16px,env(safe-area-inset-bottom)) + 54px)}}
</style>
