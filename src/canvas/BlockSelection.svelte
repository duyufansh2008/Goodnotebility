<script lang="ts">
  import {exerciseSource} from '../assistant/intelligent-answer';
  import {tr} from '../locales/i18n';
  import {flushSync,onDestroy} from 'svelte';
  import {mediaTransform,blockCenter,blockRect,contains,moveBlock,resizeBlock,rotateBlock,type Block} from './blocks';
  import {cellValue,isSheet,sheetCells,updatedSheet} from '../text/sheet';
  import type {Rows} from '../../shared/assistant-artifacts';
  import type {Camera} from '../ink/ink';
  import {rotatePoint} from './rotation';
  import Icon from '../components/Icon.svelte';
  let {block,previewItem,spread,selecting,canvas,camera,mathReady,change,preview,editText,message,focusCanvas}:{
    block:Block;previewItem:Block|null;spread?:number;selecting:boolean;canvas:HTMLCanvasElement;camera:Camera;mathReady:boolean;change:(before:Block,after:Block|null)=>boolean;
    preview:(before:Block,after:Block|null)=>void;editText:()=>void;message:(s:string)=>void;focusCanvas:()=>void
  }=$props();
  let exerciseDialog=$state<HTMLDialogElement>();
  let exercise=$state('');
  function openExercise(){
    if(block.tool!=='text')return;
    const code=exerciseSource(block.milesExercise);
    if(!code || code.includes('```')){message(tr('互动内容未能显示'));return;}
    exercise='```openui\n'+code+'\n```';
    exerciseDialog?.showModal();
  }
  type Gesture='move'|'resize'|'rotate';
  let drag=$state.raw<{id:number;mode:Gesture;x:number;y:number;base:Block;view:Camera;value:Block;moved:boolean}|null>(null);
  const shown=$derived(drag?.value ?? previewItem ?? block);
  const box=$derived.by(()=>{
    // Refresh geometry if the first formula finished loading while this block was selected.
    mathReady;
    return blockRect(shown,spread);
  });
  const corners=$derived({
    resize:rotatePoint(shown,box.right,box.bottom),
    rotate:rotatePoint(shown,(box.x+box.right)/2,box.y-30/camera.zoom)
  });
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
    const p=rotatePoint(block,x,y,-(block.rotation??0));
    const hit=cells.find(c=>contains(c,p.x,p.y));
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
    if(block!==start){message(tr("表格已在其他窗口更新，请重新编辑这个单元格"));return false;}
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
  type Point={x:number;y:number};
  let first:Point;
  let pinch:{id:number;second:Point;apply:ReturnType<typeof mediaTransform>}|undefined;
  function world(e:PointerEvent,view:Camera){
    const {left,top}=canvas.getBoundingClientRect();
    return {x:view.x+(e.clientX-left)/view.zoom,y:view.y+(e.clientY-top)/view.zoom};
  }
  function down(e:PointerEvent,mode:Gesture){
    if(e.button!==0)return;
    if(drag){
      if(!pinch && mode==='move' && drag.mode==='move' && e.pointerType==='touch' &&
        drag.value.tool==='document'){
        const second=world(e,drag.view);
        pinch={id:e.pointerId,second,apply:mediaTransform(drag.value,first,second)};
        (e.currentTarget as HTMLElement).setPointerCapture(e.pointerId);
        e.preventDefault();
      }
      return;
    }
    first=world(e,camera);
    e.preventDefault();
    if(!finishCell())return;
    const target=e.currentTarget as HTMLElement;
    target.focus({preventScroll:true});
    const {left,top}=canvas.getBoundingClientRect();
    drag={id:e.pointerId,mode,x:e.clientX-left,y:e.clientY-top,base:block,view:{...camera},value:block,moved:false};
    target.setPointerCapture(e.pointerId);
  }
  function move(e:PointerEvent){
    if(!drag || (drag.id!==e.pointerId && pinch?.id!==e.pointerId))return;
    const {base,mode,view,x,y}=drag;
    if(drag.id===e.pointerId)first=world(e,view);
    if(pinch){
      if(e.pointerId===pinch.id)pinch.second=world(e,view);
      const value=pinch.apply(first,pinch.second);
      preview(base,value);drag={...drag,value,moved:true};return;
    }
    const {left,top}=canvas.getBoundingClientRect();
    const px=e.clientX-left,py=e.clientY-top;
    const dx=px-x,dy=py-y;
    if(!drag.moved && Math.hypot(dx,dy)<3)return;
    let value:Block=base;
    if(mode==='resize'){
      const rect=blockRect(base,spread),corner=rotatePoint(base,rect.right,rect.bottom);
      const w=(corner.x-base.x)*view.zoom,h=(corner.y-base.y)*view.zoom;
      value=resizeBlock(base,1+(dx*w+dy*h)/(w*w+h*h));
    }else{
      if(mode==='move')value=moveBlock(base,dx/view.zoom,dy/view.zoom);
      else{
        const center=blockCenter(base,spread),cx=(center.x-view.x)*view.zoom,cy=(center.y-view.y)*view.zoom;
        value=rotateBlock(base,(base.rotation??0)+Math.atan2(py-cy,px-cx)-Math.atan2(y-cy,x-cx),spread);
      }
    }
    if(drag.value!==base || value!==base)preview(base,value);
    drag={...drag,value,moved:true};
  }
  function end(e:PointerEvent){
    if(!drag || (drag.id!==e.pointerId && pinch?.id!==e.pointerId))return;
    if(e.type==='pointerup')move(e);
    pinch=undefined;
    const {base,value,mode,moved}=drag;drag=null;preview(base,null);
    if(e.type!=='pointerup')return;
    if(base!==value)change(base,value);
    else if(mode==='move' && !moved && base.tool==='text')edit();
  }
  function arrows(e:KeyboardEvent,mode:Gesture){
    const x=Number(e.key==='ArrowRight')-Number(e.key==='ArrowLeft');
    const y=Number(e.key==='ArrowDown')-Number(e.key==='ArrowUp');
    if(e.key==='Escape' && drag){
      pinch=undefined;
      e.preventDefault();e.stopPropagation();
      const {base}=drag;drag=null;preview(base,null);
      return;
    }
    if(!x && !y)return;
    e.preventDefault();
    if(drag)return;
    if(mode==='resize')resize(x-y>0?1.05:1/1.05);
    else{
      const step=e.shiftKey?10:1;
      const next=mode==='move'?moveBlock(block,x*step,y*step):rotateBlock(block,(block.rotation??0)+(x-y)*step*Math.PI/180,spread);
      if(next!==block)change(block,next);
    }
  }
  onDestroy(()=>{if(drag)preview(drag.base,null);});
</script>
<div class="block-outline" style:left={(box.x-camera.x)*camera.zoom+'px'} style:top={(box.y-camera.y)*camera.zoom+'px'}
  style:width={(box.right-box.x)*camera.zoom+'px'} style:height={(box.bottom-box.y)*camera.zoom+'px'}
  style:transform-origin={`${(shown.x-box.x)*camera.zoom}px ${(shown.y-box.y)*camera.zoom}px`}
  style:transform={shown.rotation?`rotate(${shown.rotation}rad)`:null}>
  {#if selecting && !isSheet(block)}
    <button class="move-block" class:video-drag={block.tool==='document' && block.kind==='video'} class:moving={drag?.mode==='move'} aria-label={tr("拖动移动所选块，方向键可微调")}
      title={tr("拖动移动")} onpointerdown={e=>down(e,'move')} onpointermove={move} onpointerup={end} onpointercancel={end}
      onlostpointercapture={end} onkeydown={e=>arrows(e,'move')} onclick={e=>{if(e.detail===0 && block.tool==='text')edit();}}></button>
  {/if}
</div>
<button class="handle rotation" aria-label={tr("拖动旋转所选块，方向键可微调")} title={tr("拖动旋转")}
    style:left={(corners.rotate.x-camera.x)*camera.zoom+'px'} style:top={(corners.rotate.y-camera.y)*camera.zoom+'px'}
    onpointerdown={e=>down(e,'rotate')} onpointermove={move} onpointerup={end} onpointercancel={end} onlostpointercapture={end}
    onkeydown={e=>arrows(e,'rotate')}><Icon name="rotate"/></button>
<button class="handle" aria-label={tr("拖动缩放所选块，方向键可微调")} title={tr("拖动缩放")}
  style:left={(corners.resize.x-camera.x)*camera.zoom+'px'} style:top={(corners.resize.y-camera.y)*camera.zoom+'px'}
  onpointerdown={e=>down(e,'resize')} onpointermove={move} onpointerup={end} onpointercancel={end} onlostpointercapture={end}
  onkeydown={e=>arrows(e,'resize')}></button>
{#if cell && !drag}
  <div class="cell" style:transform-origin={((block.x-cell.x)*camera.zoom)+'px '+((block.y-cell.y)*camera.zoom)+'px'}
    style:transform={block.rotation?'rotate('+block.rotation+'rad)':null} style:left={(cell.x-camera.x)*camera.zoom+'px'} style:top={(cell.y-camera.y)*camera.zoom+'px'} style:width={(cell.right-cell.x)*camera.zoom+'px'} style:height={(cell.bottom-cell.y)*camera.zoom+'px'}>
    {#if original}<textarea bind:this={input} bind:value={draft} aria-label={tr("编辑第 {0} 行第 {1} 列",row+1,col+1)} maxlength="240" spellcheck="false" onkeydown={cellKey} onblur={cellBlur}></textarea>{/if}
  </div>
{/if}
<div class="block-actions material" role="group" aria-label={isSheet(block)?tr("表格块操作"):block.tool==='text'?tr("文字块操作"):block.kind==='image'?tr("图片操作"):block.name}>
  {#if block.tool==='text' || isSheet(block)}<button onclick={edit} aria-label={isSheet(block)?tr("编辑单元格"):tr("编辑文字块")} title={tr("编辑")}><Icon name="pencil"/></button>{/if}
  {#if block.tool==='text' && block.milesExercise}
    <button class="row-action" onclick={openExercise}>{tr("互动练习")}</button>
  {/if}
  <button onclick={()=>resize(1/1.2)} aria-label={tr("缩小所选块")} title={tr("缩小")}><Icon name="minus"/></button>
  <button onclick={()=>resize(1.2)} aria-label={tr("放大所选块")} title={tr("放大")}><Icon name="plus"/></button>
  {#if isSheet(block)}
    <button class="row-action" disabled={block.rows.length>=60} onclick={()=>editRow(true)} aria-label={tr("在当前行下方插入一行")}>{tr("添行")}</button>
    <button class="row-action" disabled={block.rows.length<=1} onclick={()=>editRow(false)} aria-label={tr("删除当前行")}>{tr("删行")}</button>
  {/if}
  <button class="delete" onclick={()=>change(block,null)} aria-label={tr("删除所选块")} title={tr("删除整块")}><Icon name="trash"/></button>
</div>
{#if block.tool==='text' && block.milesExercise}
  <dialog bind:this={exerciseDialog} class="exercise" data-glass-popup aria-label={tr("互动练习")} onclose={()=>exercise=''}>
    <header><strong>{tr("互动练习")}</strong><button onclick={()=>exerciseDialog?.close()}>{tr("关闭")}</button></header>
    {#if exercise}
      {#await import('../assistant/IntelligentAnswer.svelte') then view}
        <view.default answer={exercise}/>
      {:catch}<p role="status">{tr("互动内容加载失败")}</p>{/await}
    {/if}
  </dialog>
{/if}
<style>
  .exercise{margin:auto;max-height:80dvh;width:min(92vw,480px);padding:16px 20px;overflow:auto;border:none;border-radius:20px;color:var(--write-text,#172530);background:var(--write-panel,white);box-shadow:0 16px 50px #0002}
  .exercise::backdrop{background:#17253046}
  .exercise header{display:flex;align-items:center;justify-content:space-between}
  .exercise button,.block-actions .row-action{padding-inline:10px}

  .block-outline,.cell{position:absolute;pointer-events:none;outline:1.5px solid #3369a3;outline-offset:1px}
  .block-outline,.cell,.handle{z-index:2}
  .block-outline{border-radius:2px}.cell{outline-offset:-1.5px;background:#3778b40e}
  .cell textarea{pointer-events:auto;width:100%;height:100%;min-width:48px;min-height:30px;padding:3px 6px;margin:0;border:0;background:white;outline:2px solid #3369a3;font:inherit;font-size:16px;resize:none;color:#182f43}
  .move-block{position:absolute;inset:0;width:100%;min-width:0;height:100%;border-radius:1px;pointer-events:auto;cursor:grab;touch-action:none}
  .move-block:active,.move-block.moving{cursor:grabbing}
  .move-block.video-drag{height:22px;top:-22px}
  .handle{position:absolute;width:34px;min-width:34px;height:34px;transform:translate(-50%,-50%);cursor:nwse-resize;touch-action:none;-webkit-user-select:none;user-select:none}
  .handle::after{content:'';width:11px;height:11px;background:white;border:2px solid #3369a3;border-radius:3px}
  .rotation{cursor:grab;color:#3369a3}
  .rotation:active{cursor:grabbing}
  .rotation::after{content:none}
  .rotation :global(svg){width:22px;height:22px;padding:3px;background:white;border:1.5px solid #3369a3;border-radius:50%}
  .block-actions{position:absolute;z-index:2;bottom:max(16px,env(safe-area-inset-bottom));left:50%;transform:translateX(-50%);display:flex;align-items:center;padding:3px;background:#fffffff2}
  .block-actions .row-action{font-size:13px;font-weight:550}.delete{color:#a43d35}
  @media(max-width:620px){.block-actions{bottom:calc(max(16px,env(safe-area-inset-bottom)) + 54px)}}
</style>
