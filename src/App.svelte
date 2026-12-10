<script lang="ts">
  import { flushSync, onMount } from 'svelte';
  import { Drawing } from './canvas';
  import { limits, newId, validateBackup } from './ink';
  import type { Camera, Item, Tool } from './ink';
  import { openNotebook, publishNotes, readNotebook, saveChange } from './storage';
  import { fontFamily, layoutText, revealNotes, validColor, type TextItem } from './text';
  import { releaseNotes, releasePrefix } from './releases';
  import { deferGlassDuringIntro, glass } from './glass';
  import DocumentLayer from './DocumentLayer.svelte';
  import FilePanel from './FilePanel.svelte';
  import { transferPdf } from './pdf-clipboard';
  import { download, pageFrames, type DocumentItem } from './documents';
  import Icon from './Icon.svelte';
  import './write.css';

  const log=location.pathname.endsWith('/changes.html');
  const resumeGlass=log?deferGlassDuringIntro():()=>{};
  type Mode=Tool|'text';
  type Change={before:Item[];after:Item[]};
  const palette=[['石墨','#282828'],['蓝','#265ebb'],['红','#c84549'],['绿','#39805b'],['黄','#f1d53c'],['紫','#885abc']];
  const tools: {id:Mode; name:string}[]=[{id:'pencil',name:'铅笔'},{id:'eraser',name:'橡皮'},{id:'marker',name:'荧光笔'},{id:'text',name:'文字'}];
  let tool=$state<Mode>('pencil'), sizes=$state({pencil:3,eraser:26,marker:15,text:20}), angle=$state(35);
  const ranges={...limits,text:[10,72]} as const;
  let colors=$state({pencil:'#282828',marker:'#f1d53c',text:'#282828'}), panel=$state(false);
  let editing=$state.raw<TextItem|null>(null), previous:TextItem|null=null, draft=$state(''), editor=$state<HTMLTextAreaElement>(null!);
  let documents=$state.raw<DocumentItem[]>([]), filesOpen=$state(false), busy=$state(''), attachment:HTMLInputElement;
  let filePanel=$state.raw<ReturnType<typeof FilePanel>>();
  function refreshDocuments(){documents=[...engine.scene.documents.values()].sort((a,b)=>a.id.localeCompare(b.id));}
  let stopReveal=()=>{};
  let camera=$state<Camera>({x:0,y:0,zoom:1}), menu=$state(false), status=$state('正在打开'), note=$state('');
  let historyCount=$state(0), redoCount=$state(0), loaded=$state(false);
  let canvas:HTMLCanvasElement, cursor:HTMLElement, file:HTMLInputElement, more:HTMLButtonElement;
  let engine:Drawing, db:IDBDatabase|undefined, channel:BroadcastChannel|undefined;
  let history:Change[]=[], future:Change[]=[];
  const dirty=new Map<string,Item|null>();
  let writing=false, remotePending=false, revision=0, viewTimer:ReturnType<typeof setTimeout>, noteTimer:ReturnType<typeof setTimeout>;
  const settingsKey=log?'miles-write-release-view-v1':'miles-write-view-v1';
  function message(text:string) {note=text;clearTimeout(noteTimer);noteTimer=setTimeout(()=>note='',4500);}
  function remember() {
    clearTimeout(viewTimer);
    viewTimer=setTimeout(saveView,200);
  }
  function saveView(){
    if(loaded)try{localStorage.setItem(settingsKey,JSON.stringify({camera,tool,sizes,angle,colors}));}catch{}
  }
  function select(t:Mode) {
    finishText();stopReveal();panel=tool!==t || !panel;tool=t;menu=false;filesOpen=false;engine?.hide();remember();
  }
  function closePanels(){panel=false;menu=false;filesOpen=false;stopReveal();}
  function chooseColor(color:string){if(tool!=='eraser' && validColor(color)){colors[tool]=color;remember();}}
  function editAt(pos:{x:number;y:number}){
    finishText();closePanels();engine.hide();
    previous=null;
    for(const entry of engine.scene.entries.values()){
      const {stroke,box}=entry;
      if(stroke.tool==='text' && pos.x>=box.x-4 && pos.x<=box.right+4 && pos.y>=box.y-4 && pos.y<=box.bottom+4 &&
          (!previous || previous.id.localeCompare(stroke.id)<0))previous=stroke;
    }
    const item=previous ?? {id:newId(),tool:'text',...pos,width:Math.min(544,Math.max(96,canvas.clientWidth/camera.zoom-(pos.x-camera.x)-18/camera.zoom)),size:sizes.text,color:colors.text,text:''};
    if(previous)engine.setStroke(previous,false);
    flushSync(()=>{editing=item;draft=item.text;});
    editor.focus({preventScroll:true});
  }
  function inputText(){
    if(!editing)return;
    draft=editor.value;
    dirty.set(editing.id,draft.trim() ? {...editing,text:draft} : null);void flush();
  }
  function finishText(cancel=false){
    if(!editing)return;
    const before=previous, after=cancel ? before : draft.trim() ? {...editing,text:draft} : null;
    const id=editing.id;editing=null;previous=null;
    if(after)engine.setStroke(after,true);
    if(!cancel && before?.text!==after?.text){
      history.push({before:before?[before]:[],after:after?[after]:[]});future=[];counts();revision++;
    }
    if(draft!==(before?.text ?? '') || dirty.has(id)){dirty.set(id,after);void flush();}
    else if(remotePending)void sync().catch(()=>{});
  }
  function moved(c:Camera) { camera=c; if(loaded) remember(); }
  function counts() { historyCount=history.length; redoCount=future.length; }
  function closeMenu() { menu=false; more?.focus(); }
  function apply(remove:Item[],put:Item[]) {
    revision++;
    for(const s of remove){engine.setStroke(s,false);dirty.set(s.id,null);}
    for(const s of put){engine.setStroke(s,true);dirty.set(s.id,s);}
    if(remove.some(s=>s.tool==='document') || put.some(s=>s.tool==='document'))refreshDocuments();
    void flush();
  }
  async function flush() {
    if(writing || !dirty.size)return;
    if(!db){status='仅在内存 · 请导出';return;}
    writing=true;status='保存中';
    try {
      while(dirty.size){
        const batch=[...dirty];
        await saveChange(db,batch);
        for(const [id,item] of batch)if(dirty.get(id)===item)dirty.delete(id);
        channel?.postMessage('changed');
      }
      status='已存本机';
    }catch{status='保存失败 · 请导出';}
    finally{writing=false;if(remotePending && !editing && !dirty.size)void sync().catch(()=>{});}
  }
  function add(items:Item[]){if(items.length){history.push({before:[],after:items});future=[];counts();apply([],items);}}
  function undo(){if(engine?.active)return;finishText();const c=history.pop();if(c){future.push(c);counts();apply(c.after,c.before);}}
  function redo(){if(engine?.active)return;finishText();const c=future.pop();if(c){history.push(c);counts();apply(c.before,c.after);}}
  async function sync() {
    if(!db || !loaded || editing || dirty.size) {remotePending=true; return;}
    remotePending=false;
    const rev=revision, rows=await readNotebook(db);
    if(rev!==revision || editing || dirty.size) {remotePending=true; if(!editing && !dirty.size) void sync().catch(()=>{}); return;}
    const ids=new Set(rows.map(s=>s.id));
    const changed=new Set<string>();
    for(const old of engine.scene.all())if(!ids.has(old.id)){engine.scene.set(old,false);changed.add(old.id);}
    for(const s of rows){
      const old=engine.scene.get(s.id);
      if(old?.tool==='text' && s.tool==='text' && old.text!==s.text){engine.scene.set(old,false);changed.add(s.id);}
      else if(!old)changed.add(s.id);
      engine.scene.set(s,true);
    }
    const unaffected=(c:Change)=>!c.before.concat(c.after).some(s=>changed.has(s.id));
    history=history.filter(unaffected);future=future.filter(unaffected);
    counts();refreshDocuments();engine.changed();
  }
  function exportFile() {
    finishText();
    const strokes=engine.scene.all();
    const payload={format:'miles-write',version:documents.length?3:strokes.some(s=>s.tool==='text')?2:1,strokes};
    download(new Blob([JSON.stringify(payload)],{type:'application/json'}),(log?'画布更新记录-':'手写画布-')+new Date().toISOString().slice(0,10)+'.mileswrite');
    closeMenu();
  }
  async function importFile(e:Event) {
    const input=e.currentTarget as HTMLInputElement, f=input.files?.[0];input.value='';
    if(!f)return;
    try {
      if(f.size>256*1024*1024)throw Error('备份超过 256 MB');
      const items=validateBackup(JSON.parse(await f.text())).filter(s=>!engine.scene.get(s.id));
      add(items);
      if(items.length) {
        const first=items[0], p='points' in first?first.points[0]:first, z=engine.camera.zoom;
        engine.camera={x:p.x-canvas.clientWidth/(2*z),y:p.y-canvas.clientHeight/(2*z),zoom:z};engine.changed();
      }
      message(items.length?'已导入 '+items.length+' 个对象':'这些内容已在画布中');
    } catch(err) {message(err instanceof SyntaxError?'无法识别这个画布文件':String((err as Error).message));}
  }
  async function pastePdf(e:ClipboardEvent) {
    if(!loaded || e.defaultPrevented || !e.clipboardData)return;
    const target=e.target,slot=target instanceof HTMLElement && !!target.closest('[data-pdf-paste]');
    if(!slot && target instanceof HTMLElement && (target.isContentEditable || target.closest('input, textarea, select')))return;
    const file=transferPdf(e.clipboardData);
    if(!file && !slot){
      if(e.clipboardData.types.includes('text/uri-list'))message('请复制 PDF 文件本身，或从本机文件中选择');
      return;
    }
    e.preventDefault();
    try{
      const pdf=await file;
      if(pdf)await openFile(pdf);
      else message('剪贴板中没有可读取的 PDF，请复制文件本身或选择「导入本机文件」');
    }catch{message('无法读取剪贴板中的文件，请选择「导入本机文件」');}
  }
  function attach(e:Event) {
    const input=e.currentTarget as HTMLInputElement,f=input.files?.[0];input.value='';
    if(f)void openFile(f);
  }
  async function openFile(f:File) {
    if(!loaded || busy)return;
    finishText();busy='正在打开文件';
    try{
      const {importDocument}=await import('./local-media');
      const d=await importDocument(f,msg=>busy=msg);
      const zoom=Math.max(.125,Math.min(1,(canvas.clientWidth-104)/d.pages[0].width));
      d.x=camera.x+24/zoom;d.y=camera.y+24/zoom;
      const width=Math.max(...d.pages.map(p=>p.width)),height=pageFrames(d).at(-1)!.box.bottom-d.y;
      for(const other of [...documents].sort((a,b)=>a.x-b.x)){
        const frames=pageFrames(other),right=Math.max(...frames.map(f=>f.box.right));
        if(other.x<d.x+width+24 && right+24>d.x && other.y<d.y+height && frames.at(-1)!.box.bottom>d.y)d.x=right+24;
      }
      add([d]);engine.camera={x:d.x-24/zoom,y:d.y-24/zoom,zoom};engine.changed();
      closePanels();message('已打开 '+d.name);
    }catch(err){message((err as Error).message || '无法导入文件');}
    finally{busy='';}
  }
  async function saveDocument(type:'annotated'|'pdf'|'docx',d?:DocumentItem){
    if(busy)return;
    finishText();busy='正在准备导出';
    try{
      const {exportCanvas,annotatedPdf}=await import('./export-documents');
      const items=engine.scene.all(),progress=(text:string)=>busy=text;
      if(type==='annotated' && d)download(await annotatedPdf(d,items,progress),d.name.replace(/\.pdf$/i,'')+'-批注.pdf');
      else if(type!=='annotated')download(await exportCanvas(items,type,progress),'手写画布.'+type);
    }catch(err){message((err as Error).message || '无法导出文件');}
    finally{busy='';}
  }
  function key(e:KeyboardEvent) {
    if(e.isComposing || e.keyCode===229)return;
    if(e.target instanceof HTMLTextAreaElement){
      if(e.key==='Escape' || (e.key==='Enter' && (e.metaKey || e.ctrlKey))){e.preventDefault();finishText(e.key==='Escape');}
      return;
    }
    if(e.key==='Escape' && (menu || panel || filesOpen)){closePanels();return;}
    if(!loaded || (e.target instanceof HTMLElement && (e.target.isContentEditable || e.target.closest('input, select'))))return;
    if((e.metaKey || e.ctrlKey) && !e.altKey && !e.shiftKey && e.key.toLowerCase()==='v'){
      if(!busy){
        // Give the native paste command an editable selection before Safari performs its default action.
        flushSync(()=>{panel=false;menu=false;filesOpen=true;});
        filePanel?.focusPaste();
      }
      return;
    }
    if((e.metaKey||e.ctrlKey) && e.key.toLowerCase()==='z'){e.preventDefault();e.shiftKey?redo():undo();return;}
    if(e.metaKey||e.ctrlKey||e.altKey)return;
    if(e.key.toLowerCase()==='p')select('pencil');
    if(e.key.toLowerCase()==='e')select('eraser');
    if(e.key.toLowerCase()==='h')select('marker');
    if(e.key.toLowerCase()==='t')select('text');
  }
  onMount(()=>{
    let gone=false;
    engine=new Drawing(canvas,cursor,()=>tool==='text' ? null : {tool,size:sizes[tool],angle:angle*Math.PI/180,...(tool==='eraser'?{}:{color:colors[tool]})},s=>add([s]),moved,editAt);
    if(log)engine.camera.zoom=Math.max(.25,Math.min(1,(canvas.clientWidth-78)/620));
    const dismiss=()=>closePanels();
    canvas.addEventListener('pointerdown',dismiss,true);canvas.addEventListener('wheel',dismiss,true);
    window.addEventListener('pagehide',saveEditor);
    function saveEditor(){finishText();saveView();}
    try {
      const cfg=JSON.parse(localStorage.getItem(settingsKey) || '{}');
      if(cfg.camera && Number.isFinite(cfg.camera.x) && Number.isFinite(cfg.camera.y) && cfg.camera.zoom>=0.125 && cfg.camera.zoom<=8)engine.camera=cfg.camera;
      if(tools.some(t=>t.id===cfg.tool)) tool=cfg.tool;
      for(const {id} of tools) if(Number.isFinite(cfg.sizes?.[id]) && cfg.sizes[id]>=ranges[id][0] && cfg.sizes[id]<=ranges[id][1])sizes[id]=cfg.sizes[id];
      for(const id of ['pencil','marker','text'] as const)if(validColor(cfg.colors?.[id]))colors[id]=cfg.colors[id];
      if(Number.isFinite(cfg.angle) && cfg.angle>=0 && cfg.angle<=180)angle=cfg.angle;
    } catch {}
    engine.changed();
    const refresh=()=>{if(!document.hidden){void flush();void sync().catch(()=>{});}};
    window.addEventListener('keydown',key);document.addEventListener('visibilitychange',refresh);
    (async()=>{
      const seeds=log ? releaseNotes() : [];
      let rows:Item[]=seeds;
      try {
        db=await openNotebook(log);if(gone){db.close();return;}
        if('BroadcastChannel' in window){channel=new BroadcastChannel(log?'miles-write-release-updates':'miles-write-updates');channel.onmessage=()=>void sync().catch(()=>{});}
        if(log)await publishNotes(db,seeds);
        rows=await readNotebook(db);status='已存本机';
      } catch {status='仅在内存 · 请导出';}
      if(gone)return;
      for(const s of rows)engine.scene.set(s,true);
      history=rows.filter(s=>!log || !s.id.startsWith(releasePrefix)).map(s=>({before:[],after:[s]}));counts();
      refreshDocuments();loaded=true;engine.changed();
      if(log)stopReveal=revealNotes(canvas,rows.filter((s):s is TextItem=>s.tool==='text' && s.id.startsWith(releasePrefix)),engine.camera,resumeGlass);
      if(remotePending)void sync().catch(()=>{});
    })();
    return ()=>{gone=true;window.removeEventListener('keydown',key);document.removeEventListener('visibilitychange',refresh);
      window.removeEventListener('pagehide',saveEditor);canvas.removeEventListener('pointerdown',dismiss,true);canvas.removeEventListener('wheel',dismiss,true);stopReveal();
      engine.dispose();channel?.close();db?.close();clearTimeout(viewTimer);clearTimeout(noteTimer);};
  });
</script>

<svelte:window onpaste={pastePdf}/>
<main aria-label={log?'更新记录画布':'无限手写画布'} style:--grid={(24*camera.zoom)+'px'} style:--gx={(-camera.x*camera.zoom)+'px'} style:--gy={(-camera.y*camera.zoom)+'px'}>
  <DocumentLayer {documents} {camera}/>
  <canvas class="paper" bind:this={canvas} class:ready={loaded} class:typing={tool==='text'} aria-label="无限画布，鼠标或笔书写，单指平移，双指缩放。"></canvas>
  <div bind:this={cursor} class="nib-cursor" aria-hidden="true" hidden><i class="barrel-shadow"></i><i class="tip-outline"></i></div>
  {#if editing}
    <div class="editor" style:left={(editing.x-camera.x)*camera.zoom+'px'} style:top={(editing.y-camera.y)*camera.zoom+'px'} style:width={editing.width+'px'} style:transform={'scale('+camera.zoom+')'} style:--font={editing.size+'px'} style:font-family={fontFamily}>
      <textarea aria-label="编辑画布文字" bind:this={editor} value={draft} oninput={inputText} onblur={()=>finishText()} maxlength="16000" spellcheck="false" style:color={editing.color} style:height={Math.max(1,layoutText({...editing,text:draft}).lines.length)*editing.size*1.5+2+'px'}></textarea>
      <button class="done material" use:glass aria-label="完成文字编辑" onpointerdown={e=>e.preventDefault()} onclick={()=>finishText()}><Icon name="check"/></button>
    </div>
  {/if}
  <aside aria-label="绘图工具">
    <div class="tools material" use:glass>
      <span aria-hidden="true" class="selection material" style:--slot={tools.findIndex(t=>t.id===tool)} use:glass={tools.findIndex(t=>t.id===tool)*48}></span>
      {#each tools as item}
        <button class="tool" class:chosen={tool===item.id} aria-pressed={tool===item.id} aria-expanded={panel && tool===item.id} aria-controls="tool-options" aria-label={item.name} onclick={()=>select(item.id)}><Icon name={item.id}/></button>
      {/each}
    </div>
    {#if panel}
      <div class="palette material" use:glass id="tool-options" role="group" aria-label={tools.find(t=>t.id===tool)?.name+'设置'} style:--slot={tools.findIndex(t=>t.id===tool)}>
        <div class="width">
          <span class="width-dot" aria-hidden="true" style:--dot={Math.min(15,3+Math.sqrt(sizes[tool]))+'px'}></span>
          <div class="track"><span class="thumb material" aria-hidden="true" style:left={100*(sizes[tool]-ranges[tool][0])/(ranges[tool][1]-ranges[tool][0])+'%'} use:glass={sizes[tool]}></span></div>
          <input aria-label={tools.find(t=>t.id===tool)?.name+(tool==='text'?'字号':'粗细')} type="range" min={ranges[tool][0]} max={ranges[tool][1]} step={tool==='pencil'?0.2:1} bind:value={sizes[tool]} oninput={remember}/>
        </div>
        {#if tool!=='eraser'}
          <div class="swatches">
            {#each palette as [label,c]}
              <button aria-label={label+'色'} aria-pressed={colors[tool]===c} style:--swatch={c} onclick={()=>chooseColor(c)}><i></i></button>
            {/each}
            <label class="custom-color"><Icon name="palette"/><input type="color" aria-label="自选颜色" value={colors[tool]} oninput={e=>chooseColor(e.currentTarget.value)}/></label>
          </div>
        {/if}
        {#if tool==='marker'}<div class="angle"><Icon name="angle"/><div class="angle-track"><div class="track"><span class="thumb material" aria-hidden="true" style:left={angle/1.8+'%'} use:glass={angle}></span></div>
        <input aria-label="荧光笔角度" type="range" min="0" max="180" bind:value={angle} oninput={remember}></div></div>{/if}
      </div>
    {/if}
    <div class="edits material" use:glass>
      <button aria-label="撤销" disabled={!historyCount} onclick={undo}><Icon name="undo"/></button>
      <button aria-label="重做" disabled={!redoCount} onclick={redo}><Icon name="redo"/></button>
    </div>
    <div class="file-tools">
      <button class="more material" use:glass disabled={!loaded} aria-label="文件与导出" aria-expanded={filesOpen} aria-controls="file-panel" onclick={()=>{finishText();stopReveal();panel=false;menu=false;filesOpen=!filesOpen;}}><Icon name="file"/></button>
      <button class="more material" use:glass bind:this={more} aria-expanded={menu} aria-controls="options" aria-label="画布选项" onclick={()=>{panel=false;filesOpen=false;menu=!menu;stopReveal();}}><Icon name="more"/></button>
    </div>
  </aside>
  {#if filesOpen}<FilePanel bind:this={filePanel} docs={documents} busy={!!busy} choose={()=>attachment.click()} paste={openFile} save={saveDocument}/>{/if}
  {#if menu}
    <div class="menu material" use:glass id="options">
      <button aria-label="导出画布备份" disabled={!loaded} onclick={exportFile}><Icon name="download"/></button>
      <button aria-label="导入画布备份" disabled={!loaded} onclick={()=>{closeMenu();file.click();}}><Icon name="upload"/></button>
      {#if log}<a aria-label="返回主画布" href="./"><Icon name="back"/></a>{:else}<a aria-label="更新记录" href="./changes.html"><Icon name="history"/></a>{/if}
      <button aria-label="关闭选项" onclick={closeMenu}><Icon name="close"/></button>
    </div>
  {/if}
  <input class="file" type="file" bind:this={attachment} aria-label="导入本机文件" accept=".pdf,.docx,.txt,image/png,image/jpeg,image/webp,image/avif,image/gif,.heic,.heif,.bmp" onchange={attach}/>
  <input class="file" type="file" accept=".mileswrite,.json,application/json" bind:this={file} onchange={importFile}>
  <div class="zoom material" use:glass aria-label="画布缩放">
    {#if log}<a class="back" aria-label="返回手写画布" href="./"><Icon name="back"/></a>{/if}
    <button aria-label="缩小" disabled={camera.zoom<=0.125} onclick={()=>engine.zoom(camera.zoom/1.25)}><Icon name="minus"/></button>
    <button aria-label="恢复原始比例" data-zoom={camera.zoom} onclick={()=>engine.zoom(1)}><Icon name="fit"/></button>
    <button aria-label="放大" disabled={camera.zoom>=8} onclick={()=>engine.zoom(camera.zoom*1.25)}><Icon name="plus"/></button>
  </div>
  <span class="saved sr">{status}</span><span class="sr" role="status">{busy || note || (status.includes('导出') ? status : '')}</span>
  {#if busy || note || status.includes('导出')}<div class="notice material" use:glass aria-hidden="true">{busy || note || status}</div>{/if}
</main>
