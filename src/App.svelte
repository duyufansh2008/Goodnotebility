<script lang="ts">
  import { onMount } from 'svelte';
  import { Drawing } from './canvas';
  import { limits, validateBackup } from './ink';
  import type { Camera, Stroke, Tool } from './ink';
  import { openNotebook, readNotebook, saveChange } from './storage';
  import './write.css';

  const tools: {id:Tool; name:string}[]=[{id:'pencil',name:'铅笔'},{id:'eraser',name:'橡皮'},{id:'marker',name:'荧光笔'}];
  let tool=$state<Tool>('pencil'), sizes=$state({pencil:3,eraser:26,marker:15}), angle=$state(35);
  let camera=$state<Camera>({x:0,y:0,zoom:1}), menu=$state(false), status=$state('正在打开'), note=$state('');
  let historyCount=$state(0), redoCount=$state(0), loaded=$state(false);
  let canvas:HTMLCanvasElement, cursor:HTMLElement, file:HTMLInputElement, more:HTMLButtonElement;
  let engine:Drawing, db:IDBDatabase|undefined, channel:BroadcastChannel|undefined;
  let history:Stroke[][]=[], future:Stroke[][]=[];
  const dirty=new Map<string,{s:Stroke; visible:boolean}>();
  let writing=false, remotePending=false, revision=0, viewTimer:ReturnType<typeof setTimeout>, noteTimer:ReturnType<typeof setTimeout>;
  const settingsKey='miles-write-view-v1';
  function message(text:string) {note=text;clearTimeout(noteTimer);noteTimer=setTimeout(()=>note='',4500);}
  function remember() {
    clearTimeout(viewTimer);
    viewTimer=setTimeout(()=>{ try {localStorage.setItem(settingsKey,JSON.stringify({camera,tool,sizes,angle}));} catch {} },200);
  }
  function select(t:Tool) { tool=t; engine?.hide(); remember(); }
  function moved(c:Camera) { camera=c; if(loaded) remember(); }
  function counts() { historyCount=history.length; redoCount=future.length; }
  function closeMenu() { menu=false; more?.focus(); }
  function apply(strokes:Stroke[],visible:boolean) {
    if(!strokes.length) return;
    revision++;
    for(const s of strokes) {engine.scene.set(s,visible); dirty.set(s.id,{s,visible});}
    engine.changed(); void flush();
  }
  async function flush() {
    if(writing || !dirty.size) return;
    if(!db) {status='仅在内存 · 请导出';return;}
    writing=true; status='保存中';
    try {
      while(dirty.size) {
        const batch=[...dirty.values()];
        // A transaction changes the whole import or undo group together.
        const visible=batch[0].visible, group=batch.filter(v=>v.visible===visible);
        await saveChange(db,group.map(v=>v.s),visible);
        for(const item of group) if(dirty.get(item.s.id)===item) dirty.delete(item.s.id);
        channel?.postMessage('changed');
      }
      status='已存本机';
    } catch {status='保存失败 · 请导出';}
    finally {writing=false; if(remotePending && !dirty.size) void sync().catch(()=>{});}
  }
  function add(strokes:Stroke[]) {if(!strokes.length)return;history.push(strokes); future=[];counts();apply(strokes,true);}
  function undo() {if(engine?.active)return; const group=history.pop(); if(group){future.push(group);counts();apply(group,false);}}
  function redo() {if(engine?.active)return; const group=future.pop(); if(group){history.push(group);counts();apply(group,true);}}
  async function sync() {
    if(!db || !loaded || dirty.size) {remotePending=true; return;}
    remotePending=false;
    const rev=revision, rows=await readNotebook(db);
    if(rev!==revision || dirty.size) {remotePending=true; if(!dirty.size) void sync().catch(()=>{}); return;}
    const ids=new Set(rows.map(s=>s.id));
    for(const e of engine.scene.entries.values()) if(!ids.has(e.stroke.id)) engine.scene.set(e.stroke,false);
    for(const s of rows) engine.scene.set(s,true);
    history=history.map(group=>group.filter(s=>ids.has(s.id))).filter(group=>group.length);
    future=future.map(group=>group.filter(s=>!ids.has(s.id))).filter(group=>group.length);
    counts();engine.changed();
  }
  function exportFile() {
    const payload={format:'miles-write',version:1,strokes:engine.scene.all()};
    const url=URL.createObjectURL(new Blob([JSON.stringify(payload)],{type:'application/json'}));
    const a=document.createElement('a');a.href=url;a.download='手写画布-'+new Date().toISOString().slice(0,10)+'.mileswrite';
    a.click();setTimeout(()=>URL.revokeObjectURL(url),30000);closeMenu();
  }
  async function importFile(e:Event) {
    const input=e.currentTarget as HTMLInputElement, f=input.files?.[0];input.value='';
    if(!f)return;
    try {
      if(f.size>64*1024*1024)throw Error('文件超过 64 MB');
      const items=validateBackup(JSON.parse(await f.text())).filter(s=>!engine.scene.entries.has(s.id));
      add(items);
      if(items.length) {
        const p=items[0].points[0], z=engine.camera.zoom;
        engine.camera={x:p.x-canvas.clientWidth/(2*z),y:p.y-canvas.clientHeight/(2*z),zoom:z};engine.changed();
      }
      message(items.length?'已导入 '+items.length+' 笔':'这些笔划已在画布中');
    } catch(err) {message(err instanceof SyntaxError?'无法识别这个画布文件':String((err as Error).message));}
  }
  function key(e:KeyboardEvent) {
    if(e.key==='Escape' && menu){closeMenu();return;}
    if(!loaded || e.target instanceof HTMLInputElement)return;
    if((e.metaKey||e.ctrlKey) && e.key.toLowerCase()==='z'){e.preventDefault();e.shiftKey?redo():undo();return;}
    if(e.metaKey||e.ctrlKey||e.altKey)return;
    if(e.key.toLowerCase()==='p')select('pencil');
    if(e.key.toLowerCase()==='e')select('eraser');
    if(e.key.toLowerCase()==='h')select('marker');
  }
  onMount(()=>{
    let gone=false;
    engine=new Drawing(canvas,cursor,()=>({tool,size:sizes[tool],angle:angle*Math.PI/180}),s=>add([s]),moved);
    try {
      const cfg=JSON.parse(localStorage.getItem(settingsKey) || '{}');
      if(cfg.camera && Number.isFinite(cfg.camera.x) && Number.isFinite(cfg.camera.y) && cfg.camera.zoom>=0.125 && cfg.camera.zoom<=8)engine.camera=cfg.camera;
      if(tools.some(t=>t.id===cfg.tool)) tool=cfg.tool;
      for(const {id} of tools) if(cfg.sizes?.[id]>=limits[id][0] && cfg.sizes[id]<=limits[id][1])sizes[id]=cfg.sizes[id];
      if(Number.isFinite(cfg.angle) && cfg.angle>=0 && cfg.angle<=180)angle=cfg.angle;
    } catch {}
    engine.changed();
    const refresh=()=>{if(!document.hidden){void flush();void sync().catch(()=>{});}};
    window.addEventListener('keydown',key);document.addEventListener('visibilitychange',refresh);
    (async()=>{
      try {
        db=await openNotebook();if(gone){db.close();return;}
        if('BroadcastChannel' in window){channel=new BroadcastChannel('miles-write-updates');channel.onmessage=()=>void sync().catch(()=>{});}
        const rows=await readNotebook(db);if(gone)return;
        for(const s of rows)engine.scene.set(s,true);
        history=rows.map(s=>[s]); counts(); status='已存本机';
      } catch {status='仅在内存 · 请导出';}
      if(!gone){loaded=true;engine.changed();if(remotePending) void sync().catch(()=>{});}
    })();
    return ()=>{gone=true;window.removeEventListener('keydown',key);document.removeEventListener('visibilitychange',refresh);
      engine.dispose();channel?.close();db?.close();clearTimeout(viewTimer);clearTimeout(noteTimer);};
  });
</script>

<main aria-label="无限手写画布" style:--grid={(24*camera.zoom)+'px'} style:--gx={(-camera.x*camera.zoom)+'px'} style:--gy={(-camera.y*camera.zoom)+'px'}>
  <canvas bind:this={canvas} class:ready={loaded} aria-label="无限画布，仅用笔书写，单指平移，双指缩放。">无限手写画布</canvas>
  <div bind:this={cursor} class="nib-cursor" aria-hidden="true" hidden><i class="barrel-shadow"></i><i class="tip-outline"></i></div>
  <header><span class="page-icon" aria-hidden="true"></span><div><h1>手写画布</h1><span class="saved" class:warning={status.includes('导出')}>{status}</span></div></header>
  <aside aria-label="绘图工具">
    <div class="tools">
      {#each tools as item}
        <button class="tool" class:chosen={tool===item.id} aria-pressed={tool===item.id} aria-label={item.name} title={item.name} onclick={()=>select(item.id)}>
          <span aria-hidden="true" class={'illustration '+item.id}><i></i></span><span>{item.name}</span>
        </button>
      {/each}
    </div>
    <div class="width"><label for="brush-size">粗细</label><output for="brush-size">{Number(sizes[tool].toFixed(1))}</output>
      <input id="brush-size" type="range" min={limits[tool][0]} max={limits[tool][1]} step={tool==='pencil'?0.2:1} bind:value={sizes[tool]} oninput={remember} aria-label={tools.find(t=>t.id===tool)?.name+'粗细'} />
    </div>
    <div class="edits"><button aria-label="撤销" title="撤销" disabled={!historyCount} onclick={undo}>↶</button><button aria-label="重做" title="重做" disabled={!redoCount} onclick={redo}>↷</button></div>
    <button class="more" bind:this={more} aria-expanded={menu} aria-controls="options" aria-label="画布选项" title="画布选项" onclick={()=>menu=!menu}>•••</button>
  </aside>
  {#if menu}
    <div class="menu" id="options">
      <button class="close" onclick={closeMenu} aria-label="关闭选项">×</button>
      <h2>画布选项</h2>
      {#if tool==='marker'}<label class="angle">笔尖角度 <output>{angle}°</output><input aria-label="荧光笔角度" type="range" min="0" max="180" bind:value={angle} oninput={remember}></label>{/if}
      <button disabled={!loaded} onclick={exportFile}>导出画布备份 <span>↗</span></button>
      <button disabled={!loaded} onclick={()=>{closeMenu();file.click();}}>导入画布备份 <span>↙</span></button>
      <a href="./changes.html">更新记录 <span>↗</span></a>
      <p>仅用笔书写，单指平移，双指缩放。笔记保存在此浏览器中。</p>
    </div>
  {/if}
  <input class="file" type="file" accept=".mileswrite,.json,application/json" bind:this={file} onchange={importFile}>
  <div class="zoom" aria-label="画布缩放"><button aria-label="缩小" disabled={camera.zoom<=0.125} onclick={()=>engine.zoom(camera.zoom/1.25)}>−</button>
    <button class="percent" aria-label="恢复原始比例" onclick={()=>engine.zoom(1)}>{Math.round(camera.zoom*100)}%</button>
    <button aria-label="放大" disabled={camera.zoom>=8} onclick={()=>engine.zoom(camera.zoom*1.25)}>+</button></div>
  <div class="announce" role="status">{note || (status.includes('导出') ? status : '')}</div>
</main>
