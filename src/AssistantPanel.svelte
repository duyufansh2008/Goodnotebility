<script lang="ts">
  import {onMount,tick} from 'svelte';
  import {menuMotion} from './menu-motion';
  import {glass} from './glass';
  import type {Anchor} from './ai-gesture';
  import AssistantMark from './AssistantMark.svelte';
  import Icon from './Icon.svelte';
  import MathText from './MathText.svelte';
  import {readReply} from './assistant-stream';
  import {readAttachment} from './assistant-media';
  import {artifactDocument} from './assistant-output';
  import {deleteConversation,loadConversations,saveTurn,type Conversation,type Turn} from './assistant-history';
  import {documentAccept,type DocumentItem} from './documents';
  let attachment=$state.raw<Awaited<ReturnType<typeof readAttachment>>>();
  let picker=$state<HTMLInputElement>(null!),reading=$state(false),fileError=$state(''),applying=$state(false);
  async function attach(e:Event){
    const input=e.currentTarget as HTMLInputElement,file=input.files?.[0];input.value='';
    if(!file)return;
    reading=true;fileError='';
    try{attachment=await readAttachment(file);}
    catch(e){fileError=(e as Error).message;}
    finally{reading=false;}
  }
  async function addTurn(turn:Turn){
    if(historyOnly || added.has(turn.id) || applying || closing)return;
    applying=true;
    try{
      await insertOutput(turn.output);
      added=new Set([...added,turn.id]);
      try{image=await captureBoard();}catch{fileError='内容已加入。重新打开助教可刷新画面。';}
    }catch(e){fileError=(e as Error).message;}
    finally{applying=false;}
  }
  async function excel(doc:DocumentItem){
    try{await (await import('./assistant-xlsx')).saveWorkbook(doc.name,doc.rows!);}
    catch{fileError='Excel 下载失败，请重试';}
  }
  let {anchor,capture,auto,historyOnly,closed,captureBoard,insertOutput}:{captureBoard:()=>Promise<string>;insertOutput:(out:string|DocumentItem)=>Promise<void>;anchor:Anchor;capture:Promise<string>|undefined;auto:boolean;historyOnly:boolean;closed:()=>void}=$props();
  const chatId=crypto.randomUUID();
  let added=$state.raw(new Set<string>());
  let showHistory=$state(false),conversations=$state.raw<Conversation[]>([]),activeChat=$state.raw<Conversation>();
  let historyBusy=$state(false),historyError=$state('');
  const dateFormat=new Intl.DateTimeFormat('zh-CN',{dateStyle:'short',timeStyle:'short'});
  const chatTitle=(chat:Conversation)=>chat.turns[0].question || '讲解画面';
  async function openHistory(){
    if(pending || applying || closing || historyBusy)return;
    showHistory=true;activeChat=undefined;historyBusy=true;historyError='';
    if(scroll)scroll.scrollTop=0;
    try{
      conversations=await loadConversations();
    }catch{historyError='对话记录暂时无法读取';}
    finally{historyBusy=false;}
  }
  async function removeChat(chat:Conversation){
    if(historyBusy || applying || closing)return;
    historyBusy=true;historyError='';
    try{
      await deleteConversation(chat.id);
      conversations=conversations.filter(record=>record.id!==chat.id);
      if(chat.id===chatId)turns=[];
      if(activeChat?.id===chat.id)activeChat=undefined;
    }catch{historyError='无法删除对话，请重试';}
    finally{historyBusy=false;}
  }
  function returnToChat(){showHistory=false;activeChat=undefined;void bottom();}
  let dialog:HTMLDialogElement,context:HTMLSpanElement,surface:HTMLDivElement,card:HTMLDivElement,trigger:HTMLDivElement,lens:HTMLDivElement,scroll:HTMLDivElement;
  let motion:ReturnType<typeof menuMotion>;
  let question=$state(''),image=$state(''),turns=$state.raw<Turn[]>([]),phase=$state<''|'上传中'|'思考中'|'回答中'>(''),error=$state(''),closing=$state(false);
  const pending=$derived(!!phase);
  let partial=$state(''),current=$state(''),lastQuestion='',request:AbortController|undefined;
  let viewport=$state({x:0,y:0,w:innerWidth,h:innerHeight});
  const width=$derived(Math.min(448,viewport.w-24)),height=$derived(Math.min(500,viewport.h-24));
  const clamp=(n:number,a:number,b:number)=>Math.max(a,Math.min(b,n));
  const left=$derived(viewport.x+clamp(anchor.x+(anchor.x+width+30<=viewport.w?18:-width-18),12,viewport.w-width-12));
  const top=$derived(viewport.y+clamp(anchor.y-height*.4,12,viewport.h-height-12));
  function close(){
    if(closing)return;
    closing=true;request?.abort();motion.target(false);
  }
  async function bottom(){await tick();if(scroll)scroll.scrollTop=scroll.scrollHeight;}
  async function ask(text:string){
    if(!image || pending || applying || reading || closing)return;
    current=text.trim() || (attachment?'请总结附件内容':'');lastQuestion=current;question='';partial='';phase='上传中';error='';void bottom();
    const controller=new AbortController();request=controller;
    let answer='',frame=0;
    function show(){
      frame=0;
      const follow=scroll.scrollHeight-scroll.scrollTop-scroll.clientHeight<48;
      partial=answer;
      if(follow)void bottom();
    }
    try{
      const history=turns.slice(-3).flatMap(t=>[{role:'user',content:t.question || '解释这张画布'},{role:'assistant',content:(t.answer+(typeof t.output!=='string' && t.output.rows?'\n'+JSON.stringify(t.output.rows):'')).slice(0,6000)}]);
      const response=await fetch('./api/ask',{method:'POST',headers:{'Content-Type':'application/json',Accept:'text/event-stream'},signal:controller.signal,
        body:JSON.stringify({image,question:current,history,canvasActions:true,...(attachment && {pages:attachment.pages})})});
      const proposal=await readReply(response,()=>{phase='思考中';},text=>{
        phase='回答中';answer+=text;if(!frame)frame=requestAnimationFrame(show);
      });
      if(!answer.trim())throw Error('没有收到回答，请重试');
      const follow=scroll.scrollHeight-scroll.scrollTop-scroll.clientHeight<48;
      if(controller.signal.aborted || closing)return;
      const prior=turns.at(-1);
      if(proposal?.kind==='previous' && !prior)throw Error('没有可加入画板的上一条回答');
      const output=!proposal?answer:proposal.kind==='previous'?prior!.output:proposal.kind==='text'?proposal.text:artifactDocument(proposal);
      const turn={id:crypto.randomUUID(),question:current,answer:proposal?.kind==='text'?proposal.text:answer,output};
      cancelAnimationFrame(frame);frame=0;
      turns=[...turns,turn];current='';partial='';
      try{await saveTurn(chatId,turn);}catch{fileError='当前回答未能保存到对话记录';}
      if(proposal?.place && text.trim()){
        if(proposal.kind==='previous' && prior){
          if(!added.has(prior.id))await addTurn(prior);
          if(added.has(prior.id))added=new Set([...added,turn.id]);
        }else await addTurn(turn);
      }
      if(follow)void bottom();
    }catch(e){
      if(!controller.signal.aborted){
        partial=answer;error=navigator.onLine?(e instanceof TypeError?'连接已中断，请重试':(e as Error).message):'当前离线，联网后可重试';
      }
    }finally{cancelAnimationFrame(frame);phase='';request=undefined;}
  }
  function enter(e:KeyboardEvent){
    if(e.key==='Enter' && !e.shiftKey && !e.isComposing && e.keyCode!==229){e.preventDefault();if(question.trim() || attachment)void ask(question);}
  }
  onMount(()=>{
    let alive=true;
    const v=window.visualViewport;
    const resize=()=>{viewport={x:v?.offsetLeft??0,y:v?.offsetTop??0,w:v?.width??innerWidth,h:v?.height??innerHeight};};
    resize();
    // Land on the context label without activating a button or opening the touch keyboard.
    context.setAttribute('autofocus','');
    dialog.showModal();
    if(document.activeElement!==context)context.focus({preventScroll:true});
    motion=menuMotion(surface,card,lens,trigger,()=>{dialog.close();closed();});motion.target(true);
    v?.addEventListener('resize',resize);v?.addEventListener('scroll',resize);
    if(historyOnly)void openHistory();
    else capture?.then(result=>{if(alive && !closing){image=result;if(auto)void ask('');}}).catch(()=>{if(alive)error='当前画面读取失败，请关闭后再试';});
    return ()=>{alive=false;motion.dispose();request?.abort();v?.removeEventListener('resize',resize);v?.removeEventListener('scroll',resize);};
  });
</script>
{#snippet messages(entries:Turn[],canAdd:boolean)}
  {#each entries as turn (turn.id)}
    {#if turn.question}<p class="question"><MathText text={turn.question}/></p>{/if}
    <div class="answer"><MathText text={turn.answer}/></div>
    {#if typeof turn.output!=='string'}
      {#each turn.output.pages as page}<img class="output" src={page.image} alt={turn.output.name}/>{/each}
    {/if}
    <div class="actions">
      {#if canAdd}
        <button type="button" class="read" disabled={added.has(turn.id) || applying || pending} onclick={()=>addTurn(turn)}>{added.has(turn.id)?'已加入画板':'加入画板'}</button>
      {/if}
      {#if typeof turn.output!=='string' && turn.output.kind==='sheet'}
        {@const doc=turn.output}<button type="button" class="read" onclick={()=>excel(doc)}>下载 Excel</button>
      {/if}
    </div>
  {/each}
{/snippet}
<dialog bind:this={dialog} aria-label={historyOnly?'历史对话':'画布问答'} oncancel={e=>{e.preventDefault();void close();}}>
  <div class="burst" bind:this={trigger} aria-hidden="true" style:left={anchor.x+'px'} style:top={anchor.y+'px'}>{#if auto}<AssistantMark scatter/>{/if}</div>
  <div class="surface" bind:this={surface} style:left={left+'px'} style:top={top+'px'} style:width={width+'px'} style:height={height+'px'}>
    <div class="lens menu-skin material" bind:this={lens} use:glass aria-hidden="true"></div>
    <div class="card" bind:this={card}>
    <header>
      {#if image && !showHistory}<img src={image} alt="本次提问使用的可见画布截图"/>{/if}
      <span class="context" bind:this={context} tabindex="-1">{showHistory || historyOnly?'历史对话':image?'本次画面':'当前画面'}</span>
      {#if !showHistory && !historyOnly}<span class="status" role="status" aria-atomic="true">{phase || (!image && !error?'正在截取…':'')}</span>{/if}
      <div class="header-actions">
        {#if !historyOnly}
          <button type="button" class="history-toggle" aria-pressed={showHistory} disabled={pending || applying || historyBusy}
            onclick={()=>showHistory?returnToChat():void openHistory()}>{showHistory?'返回当前对话':'历史对话'}</button>
        {/if}
        <button aria-label="关闭画布助教" onclick={close}><Icon name="close"/></button>
      </div>
    </header>
    <div class="body" bind:this={scroll}>
    {#if showHistory || historyOnly}
      {#if historyError}<p class="status" role="alert">{historyError}</p>{/if}
      {#if activeChat}
        <button type="button" class="read back" onclick={()=>{activeChat=undefined;scroll.scrollTop=0;}}>← 返回对话列表</button>
        {@render messages(activeChat.turns,!historyOnly)}
      {:else if conversations.length}
        <ul class="history-list" aria-label="历史对话列表">
          {#each conversations as chat (chat.id)}
            <li>
              <button type="button" class="history-entry" disabled={historyBusy}
                onclick={()=>{activeChat=chat;scroll.scrollTop=0;}}>
                <span>{chatTitle(chat)}</span>
                <time datetime={new Date(chat.updated).toISOString()}>{dateFormat.format(chat.updated)}</time>
              </button>
              <button type="button" class="history-delete" title="删除对话" aria-label={'删除对话 '+chatTitle(chat)}
                disabled={historyBusy} onclick={()=>removeChat(chat)}><Icon name="trash"/></button>
            </li>
          {/each}
        </ul>
      {:else if !historyError}<p class="status" role="status">{historyBusy?'正在读取…':'暂无历史对话'}</p>{/if}
      {#if fileError}<p class="status" role="alert">{fileError}</p>{/if}
    {:else}
      <div role="log" aria-label="助教对话" aria-live="polite">
        {@render messages(turns,true)}
      </div>
      {#if current}<p class="question"><MathText text={current}/></p>{/if}
      {#if partial}<div class="answer" aria-live="off"><MathText text={partial}/></div>{/if}
      {#if error}<p class="status" role="alert">{error}</p>{#if image}<button class="read" onclick={()=>ask(lastQuestion)}>重试</button>{/if}
      {:else if !auto && !turns.length && !pending && image}<button class="read" onclick={()=>ask('')}>讲解当前画面 <span aria-hidden="true">↗</span></button>{/if}
    {/if}
    </div>
    {#if !showHistory && !historyOnly}
    <footer>
      {#if fileError}<p class="status" role="alert">{fileError}</p>{/if}
      {#if attachment || reading}<div class="attachment">
        <span>{reading?'正在读取附件…':attachment?.name+' · '+attachment?.pages.length+' 页预览'}</span>
        <button type="button" aria-label="移除附件" disabled={pending || reading} onclick={()=>{attachment=undefined;fileError='';}}><Icon name="close"/></button>
      </div>{/if}
      <input class="file" type="file" bind:this={picker} onchange={attach} aria-label="选择助教附件" accept={documentAccept}/>
      <form onsubmit={e=>{e.preventDefault();if(question.trim() || attachment)void ask(question);}}>
      <button type="button" aria-label="上传文档或图片" title="上传文档或图片" disabled={pending || reading} onclick={()=>picker.click()}><Icon name="upload"/></button>
      <textarea aria-label="向画布助教提问" placeholder={turns.length?'继续追问…':'想问这张画布什么？'} rows="1" maxlength="2000" bind:value={question} onkeydown={enter}></textarea>
      <button class="send" aria-label="发送提问" disabled={!image || (!question.trim() && !attachment) || pending || applying || reading || closing}><span aria-hidden="true">↑</span></button>
    </form></footer>
    {/if}
    </div>
  </div>
</dialog>
<style>
  dialog{position:fixed;inset:0;margin:0;padding:0;border:0;max-width:none;max-height:none;width:100%;height:100%;background:transparent;color:#302e2b;font:inherit;overflow:hidden}
  dialog::backdrop{background:#393b4020}
  .context:focus{outline:none}
  .surface{position:fixed;isolation:isolate;border-radius:24px}
  .lens{pointer-events:none}
  .card{position:absolute;inset:0;border-radius:24px;display:flex;flex-direction:column;overflow:hidden;opacity:0}
  .card::before{content:'';position:absolute;inset:0;z-index:-1;border-radius:inherit;background:linear-gradient(145deg,#fffdf6ae,#f7f6f2b0)}
  .burst{position:fixed;z-index:1;width:50px;height:50px;transform:translate(-50%,-50%);pointer-events:none;color:#493e39}
  header{display:flex;align-items:center;gap:9px;min-height:56px;padding:6px 10px 6px 16px;border-bottom:1px solid #474d5719}
  header img{width:44px;height:34px;object-fit:contain;border:1px solid #51453428;border-radius:6px;background:#f6f7f9}
  .context,.status{font-size:13px;color:#515863}.context{font-weight:550}.status{font-size:12px}
  header .status:not(:empty)::before{content:'';display:inline-block;width:6px;height:6px;border-radius:50%;margin:0 6px 1px 2px;background:#406b83}
  .header-actions{display:flex;align-items:center;gap:4px;margin-left:auto}
  .history-toggle{width:auto;white-space:nowrap;padding:0 10px;font-size:13px;color:#51453d}
  .body{flex:1;min-height:0;overflow:auto;overscroll-behavior:contain;padding:6px 20px 12px;scrollbar-width:thin}
  .answer,.question{white-space:pre-wrap;overflow-wrap:anywhere;line-height:1.65;font-size:15px;user-select:text;margin:10px 0 18px}.question{margin-left:auto;width:fit-content;max-width:88%;background:#eee5da;color:#4c4039;border-radius:14px 14px 4px 14px;padding:7px 12px}
  .read{display:inline-flex;gap:8px;min-height:40px;height:auto;padding:8px 14px;border:1px solid #68574434;color:#744238;font-size:14px}
  .back{margin:6px 0}
  .history-list{list-style:none;margin:0;padding:0}
  .history-list li{display:flex;align-items:center;border-bottom:1px solid #474d5719;gap:6px}
  .history-entry{flex:1;display:grid;align-content:center;justify-items:start;gap:4px;min-width:0;height:auto;min-height:62px;padding:8px;text-align:left}
  .history-entry span{max-width:100%;overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
  .history-entry time{font-size:12px;color:#515863}
  .history-delete{flex:none;color:#744238}
  .output{display:block;max-width:100%;height:auto;border:1px solid #47545c26;border-radius:6px;margin:6px 0}
  .actions,.attachment{display:flex;align-items:center;gap:6px;flex-wrap:wrap}
  .actions{margin:-6px 0 16px}.actions .read{font-size:13px}
  .attachment{justify-content:space-between;flex-wrap:nowrap;font-size:13px;padding:0 4px 4px}
  .attachment span{overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
  .attachment button{flex:none;width:32px;height:32px}
  footer{padding:8px 12px 12px}
  form{display:flex;align-items:center;gap:6px;background:#fffdfae6;border:1px solid #5c49382e;border-radius:19px;padding:4px 5px 4px 12px}form:focus-within{outline:2px solid #96685966}
  textarea{min-width:0;flex:1;border:0;background:transparent;font:inherit;font-size:16px;line-height:1.5;color:inherit;resize:none;outline:none}.send{background:#343d46;color:white;width:38px;min-width:38px;height:38px;border-radius:15px;font:24px/1 sans-serif}
  @media(prefers-reduced-motion:reduce){.burst :global(svg){visibility:hidden}}
</style>
