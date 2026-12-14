<script lang="ts">
  import {language,tr} from '../locales/i18n';
  import {onMount,tick} from 'svelte';
  import type {BoardChat} from './board-chat';
  import AssistantFrame from './AssistantFrame.svelte';
  import TextFormats from '../text/TextFormats.svelte';
  import type {Camera} from '../ink/ink';
  import type {Anchor} from '../ink/ai-gesture';
  import Icon from '../components/Icon.svelte';
  import MathText from '../text/MathText.svelte';
  import IntelligentAnswer from './IntelligentAnswer.svelte';
  import {validProposal} from '../../shared/assistant-artifacts';
  import {requestedPlacement} from './intelligent-answer';
  import {largeRequest,requestedPages} from './assistant-pages';
  import {boardSession,tutorBody,type BoardView,type PendingEdit} from './assistant-board';
  import {scoped} from '../app/access';
  import {readReply} from './assistant-stream';
  import {readAttachment,attachmentPages} from './assistant-media';
  import {artifactDocument} from './assistant-output';
  import {tutorHistory,deleteConversation,loadConversation,loadConversations,saveTurn,type Source,type Conversation,type Summary,type Turn} from './assistant-history';
  import {assistantAccept,type DocumentItem} from '../documents/documents';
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
      capturedVersion='';
      try{useCapture(await captureBoard());}catch{fileError=tr("内容已加入。重新打开助教可刷新画面。");}
    }catch(e){fileError=(e as Error).message;}
    finally{applying=false;}
  }
  async function excel(doc:DocumentItem){
    try{await (await import('./assistant-xlsx')).saveWorkbook(doc.name,doc.rows!);}
    catch{fileError=tr("Excel 下载失败，请重试");}
  }
  const directoryKey=scoped('miles-write-tutor-directory');
  let includeFiles=$state(true);
  function rememberDirectory(){
    try{localStorage.setItem(directoryKey,String(includeFiles));}catch{}
  }
  let suggestion=$state.raw<{turn:string;change:PendingEdit}>();
  let {focusId,assistantView,applyEdit,locate,object,origin,positionChat,panPaper,capture,auto,historyOnly,closed,captureBoard,insertOutput,camera,restore,captureVersion}:{
    focusId?:string;assistantView:(focusId?:string)=>BoardView;applyEdit:(edit:PendingEdit)=>boolean;
    locate:(source:Source)=>boolean;object:BoardChat;origin:Anchor & {scale:number};positionChat:(object:BoardChat,commit:boolean)=>void;panPaper:(dx:number,dy:number)=>void;restore:boolean;captureVersion:()=>string;camera:Camera;captureBoard:()=>Promise<Capture>;insertOutput:(out:string|DocumentItem)=>Promise<void>;capture:Promise<Capture>|undefined;auto:boolean;historyOnly:boolean;closed:()=>void}=$props();
  const chatId=$derived(object.id);
  type Capture={image:string;version:string};
  let restoring=$state(false),capturedVersion='';
  function useCapture(result:Capture){
    image=result.image;capturedVersion=result.version;
  }
  let added=$state.raw(new Set<string>());
  let showHistory=$state(false),moreHistory=$state(false),conversations=$state.raw<Summary[]>([]),activeChat=$state.raw<Conversation>();
  let historyBusy=$state(false),historyError=$state('');
  const dateFormat=new Intl.DateTimeFormat(language,{dateStyle:'short',timeStyle:'short'});
  const chatTitle=(chat:Summary)=>chat.title || tr("讲解画面");
  async function openHistory(more=false){
    if(pending || applying || closing || historyBusy)return;
    showHistory=true;activeChat=undefined;historyBusy=true;historyError='';
    if(scroll && !more)scroll.scrollTop=0;
    try{
      const page=await loadConversations(more?conversations.at(-1):undefined);
      conversations=more?[...conversations,...page.rows]:page.rows;
      moreHistory=page.more;
    }catch{historyError=tr("对话记录暂时无法读取");}
    finally{historyBusy=false;}
  }
  async function seeChat(id:string){
    historyBusy=true;historyError='';
    try{
      activeChat=await loadConversation(id);
      if(!activeChat)throw Error();
      scroll.scrollTop=0;
    }catch{historyError=tr('对话记录暂时无法读取');}
    finally{historyBusy=false;}
  }
  async function removeChat(chat:Summary){
    if(historyBusy || applying || closing)return;
    historyBusy=true;historyError='';
    try{
      await deleteConversation(chat.id);
      conversations=conversations.filter(record=>record.id!==chat.id);
      if(chat.id===chatId)turns=[];
      if(activeChat?.id===chat.id)activeChat=undefined;
    }catch{historyError=tr("无法删除对话，请重试");}
    finally{historyBusy=false;}
  }
  function returnToChat(){showHistory=false;activeChat=undefined;void bottom();}
  let shell:ReturnType<typeof AssistantFrame>,scroll:HTMLDivElement;
  let composer=$state<HTMLTextAreaElement>(null!);
  export function focusFrame(){shell?.focusFrame();}
  let question=$state(''),image=$state(''),turns=$state.raw<Turn[]>([]),phase=$state(''),error=$state(''),closing=$state(false);
  const pending=$derived(!!phase);
  let partial=$state(''),current=$state(''),lastQuestion='',request:AbortController|undefined;
  function close(){
    if(closing)return;
    closing=true;request?.abort();closed();
  }
  async function bottom(){await tick();if(scroll)scroll.scrollTop=scroll.scrollHeight;}
  function followSource(source:Source){
    if(!locate(source))fileError=tr('原件已变化，请重新提问');
  }
  function acceptEdit(){
    if(!suggestion || pending)return;
    const {turn,change}=suggestion;
    suggestion=undefined;
    if(!applyEdit(change)){fileError=tr('原件已变化，请重新提问');return;}
    added=new Set([...added,turn]);
    fileError='';
  }
  async function ask(text:string){
    if(!image || restoring || pending || applying || reading || closing)return;
    current=text.trim() || (attachment?tr("请总结附件内容"):'');lastQuestion=current;question='';partial='';phase=tr("上传中");error='';void bottom();
    suggestion=undefined;fileError='';
    const controller=new AbortController();request=controller;
    let answer='',frame=0;
    function show(){
      frame=0;
      const follow=scroll.scrollHeight-scroll.scrollTop-scroll.clientHeight<48;
      partial=answer;
      if(follow)void bottom();
    }
    try{
      const latest=captureVersion();
      if(latest!==capturedVersion){
        const next=await captureBoard();if(controller.signal.aborted)return;
        if(next.version!==captureVersion())throw Error(tr('画面已变化，请重新提问'));
        useCapture(next);
      }
      const history=tutorHistory(turns,includeFiles && !!text.trim());
      // Automatic explanations stay scoped to the visible area. Only typed questions may inspect files.
      const session=includeFiles && text.trim()?boardSession(assistantView(focusId)):undefined;
      const selected=attachment || session?requestedPages(text):[];
      if(selected.length)phase=tr('正在查看画板资料…');
      const pages=attachment?await attachmentPages(attachment,selected,controller.signal):undefined;
      if(!attachment)await session?.prefetch(text,selected,controller.signal);
      let proposal,edit:PendingEdit|undefined;
      for(;;){
        const body=await tutorBody({language,image,question:current,history,protocol:"chatkit",threadId:chatId,canvasActions:true,
          pages,board:session?.input},controller.signal);
        session?.check();
        const response=await fetch('./api/ask',{method:'POST',headers:{'Content-Type':'application/json',Accept:'text/event-stream'},signal:controller.signal,body});
        if(response.status===413)throw largeRequest();
        const result=await readReply(response,()=>{phase=tr("思考中");},text=>{
          phase=tr("回答中");answer+=text;if(!frame)frame=requestAnimationFrame(show);
        });
        controller.signal.throwIfAborted();session?.check();
        if(!result || validProposal(result)){proposal=result;break;}
        if(!session)throw Error(tr('生成的画板内容无效'));
        cancelAnimationFrame(frame);frame=0;partial=answer='';
        if(result.kind==='edit'){
          edit=session.edit(result);answer=edit.summary;break;
        }
        phase=tr('正在查看画板资料…');
        if(result.kind==='search')await session.search(result,controller.signal);
        else await session.inspect(result,controller.signal);
      }
      if(!answer.trim() && proposal)answer=proposal.kind==='text'?proposal.text:proposal.kind==='previous'?tr("上一条回答已准备好。"):proposal.title;
      if(!answer.trim())throw Error(tr("没有收到回答，请重试"));
      const follow=scroll.scrollHeight-scroll.scrollTop-scroll.clientHeight<48;
      if(controller.signal.aborted || closing)return;
      const prior=turns.at(-1);
      if(proposal?.kind==='previous' && (!prior || prior.edit))throw Error(tr("没有可加入画板的上一条回答"));
      const output=!proposal?answer:proposal.kind==='previous'?prior!.output:proposal.kind==='text'?proposal.text:artifactDocument(proposal);
      const turn:Turn={id:crypto.randomUUID(),sources:session?.sources,edit:!!edit,question:current,answer:proposal?.kind==='text'?proposal.text:answer,output};
      cancelAnimationFrame(frame);frame=0;
      if(edit)suggestion={turn:turn.id,change:edit};
      turns=[...turns,turn];current='';partial='';attachment=undefined;
      try{await saveTurn(chatId,turn);}catch{fileError=tr("当前回答未能保存到对话记录");}
      if(proposal?.place && requestedPlacement(text) && !controller.signal.aborted && !closing){
        if(proposal.kind==='previous' && prior){
          if(!added.has(prior.id))await addTurn(prior);
          if(added.has(prior.id))added=new Set([...added,turn.id]);
        }else await addTurn(turn);
      }
      if(follow)void bottom();
    }catch(e){
      if(!controller.signal.aborted){
        partial=answer;error=navigator.onLine?(e instanceof TypeError?tr("连接已中断，请重试"):(e as Error).message):tr("当前离线，联网后可重试");
      }
    }finally{cancelAnimationFrame(frame);phase='';request=undefined;}
  }
  function enter(e:KeyboardEvent){
    if(e.key==='Enter' && !e.shiftKey && !e.isComposing && e.keyCode!==229){e.preventDefault();if(question.trim() || attachment)void ask(question);}
  }
  onMount(()=>{
    let alive=true;
    try{includeFiles=localStorage.getItem(directoryKey)!=='false';}catch{}
    if(restore){
      restoring=true;
      void loadConversation(chatId).then(chat=>{if(alive && chat)turns=chat.turns;})
        .catch(()=>{if(alive)fileError=tr("历史对话读取失败");}).finally(()=>{if(alive){restoring=false;void bottom();}});
    }
    if(historyOnly)void openHistory();
    else capture?.then(result=>{if(alive && !closing){useCapture(result);if(auto)void ask('');}}).catch(()=>{if(alive)error=tr("当前画面读取失败，请关闭后再试");});
    return ()=>{alive=false;request?.abort();};
  });
</script>
{#snippet messages(entries:Turn[],canAdd:boolean)}
  {#each entries as turn (turn.id)}
    {#if turn.question}<div class="question"><MathText text={turn.question}/></div>{/if}
    {#if turn.sources?.length}
      <div class="sources"><span>{tr('已查看')}</span>
        {#each turn.sources as source}
          {#if canAdd}
            <button type="button" class="source" title={source.label} disabled={pending} onclick={()=>followSource(source)}>{source.label} ↗</button>
          {:else}<span>{source.label}</span>{/if}
        {/each}
      </div>
    {/if}
    {#if turn.edit}
      <div class="edit-preview"><strong>{tr('预览修改')}</strong><div>{turn.answer}</div></div>
    {:else}<div class="answer"><IntelligentAnswer answer={turn.answer}/></div>{/if}
    {#if typeof turn.output!=='string'}
      {#each turn.output.pages as page}<img class="output" src={page.image} alt={turn.output.name}/>{/each}
    {/if}
    <div class="actions">
      {#if canAdd && turn.edit && suggestion?.turn===turn.id}
        <button type="button" class="read" onclick={acceptEdit} disabled={pending}>{tr('应用到原件')}</button>
        <button type="button" class="read" onclick={()=>suggestion=undefined}>{tr('取消')}</button>
      {:else if turn.edit && added.has(turn.id)}
        <span class="status">{tr('已修改，可在画板撤销')}</span>
      {:else if canAdd && !turn.edit}
        <button type="button" class="read" disabled={added.has(turn.id) || applying || pending} onclick={()=>addTurn(turn)}>{added.has(turn.id)?tr("已加入画板"):tr("加入画板")}</button>
      {/if}
      {#if typeof turn.output!=='string' && turn.output.kind==='sheet'}
        {@const doc=turn.output}<button type="button" class="read" onclick={()=>excel(doc)}>{tr("下载 Excel")}</button>
      {/if}
    </div>
  {/each}
{/snippet}
<AssistantFrame bind:this={shell} {object} {origin} {positionChat} {panPaper} {camera} {auto} {restore} label={historyOnly?tr("历史对话"):tr("画布问答")} {close}>
  {#snippet children({onkeydown,...drag})}
    <header {...drag}>
      <button type="button" class="move-chat" aria-label={tr("移动聊天框")} title={tr("拖动移动聊天框，方向键可微调")} {onkeydown}>
        {#if image && !showHistory}<img src={image} alt={tr("本次提问使用的可见画布截图")}/>{/if}
        <span class="context">{showHistory || historyOnly?tr("历史对话"):image?tr("本次画面"):tr("当前画面")}</span>
      </button>
      {#if !showHistory && !historyOnly}<span class="status" role="status" aria-atomic="true">{phase || (!image && !error?tr("正在截取…"):'')}</span>{/if}
      <div class="header-actions">
        {#if !historyOnly}
          <button type="button" class="history-toggle" aria-pressed={showHistory} disabled={pending || applying || historyBusy}
            onclick={()=>showHistory?returnToChat():void openHistory()}>{showHistory?tr("返回当前对话"):tr("历史对话")}</button>
        {/if}
        <button aria-label={tr("关闭画布助教")} onclick={close}><Icon name="close"/></button>
      </div>
    </header>
    <div class="body" bind:this={scroll}>
    {#if showHistory || historyOnly}
      {#if historyError}<p class="status" role="alert">{historyError}</p>{/if}
      {#if activeChat}
        <button type="button" class="read back" onclick={()=>{activeChat=undefined;scroll.scrollTop=0;}}>{tr("← 返回对话列表")}</button>
        {@render messages(activeChat.turns,!historyOnly)}
      {:else if conversations.length || moreHistory}
        <ul class="history-list" aria-label={tr("历史对话列表")}>
          {#each conversations as chat (chat.id)}
            <li>
              <button type="button" class="history-entry" disabled={historyBusy}
                onclick={()=>seeChat(chat.id)}>
                <span>{chatTitle(chat)}</span>
                <time datetime={new Date(chat.updated).toISOString()}>{dateFormat.format(chat.updated)}</time>
              </button>
              <button type="button" class="history-delete" title={tr("删除对话")} aria-label={tr("删除对话 ")+chatTitle(chat)}
                disabled={historyBusy} onclick={()=>removeChat(chat)}><Icon name="trash"/></button>
            </li>
          {/each}
        </ul>
        {#if moreHistory}<button type="button" class="read" disabled={historyBusy} onclick={()=>openHistory(true)}>{tr('加载更早的对话')}</button>{/if}
      {:else if !historyError}<p class="status" role="status">{historyBusy?tr("正在读取…"):tr("暂无历史对话")}</p>{/if}
      {#if fileError}<p class="status" role="alert">{fileError}</p>{/if}
    {:else}
      <div role="log" aria-label={tr("助教对话")} aria-live="polite">
        {@render messages(turns,true)}
      </div>
      {#if current}<div class="question"><MathText text={current}/></div>{/if}
      {#if partial}<div class="answer" aria-live="off"><IntelligentAnswer answer={partial} streaming={pending}/></div>{/if}
      {#if error}<p class="status" role="alert">{error}</p>{#if image}<button class="read" onclick={()=>ask(lastQuestion)}>{tr("重试")}</button>{/if}
      {:else if !auto && !turns.length && !pending && image}<button class="read" onclick={()=>ask('')}>{tr("讲解当前画面")} <span aria-hidden="true">↗</span></button>{/if}
    {/if}
    </div>
    {#if !showHistory && !historyOnly}
    <footer>
      <label class="scope"><input type="checkbox" bind:checked={includeFiles} onchange={()=>tick().then(rememberDirectory)} disabled={pending}/>
        {tr('提问时发送本画板目录，按需读取资料和录音文稿')}</label>
      <TextFormats field={()=>composer}/>
      {#if fileError}<p class="status" role="alert">{fileError}</p>{/if}
      {#if attachment || reading}<div class="attachment">
        <span>{reading?tr("正在读取附件…"):attachment?.name+' · '+tr("{0} 页预览",attachment?.pages.length ?? 0)}</span>
        <button type="button" aria-label={tr("移除附件")} disabled={pending || reading} onclick={()=>{attachment=undefined;fileError='';}}><Icon name="close"/></button>
      </div>{/if}
      <input class="file" type="file" bind:this={picker} onchange={attach} aria-label={tr("选择助教附件")} accept={assistantAccept}/>
      <form onsubmit={e=>{e.preventDefault();if(question.trim() || attachment)void ask(question);}}>
      <button type="button" aria-label={tr("上传文档或图片")} title={tr("上传文档或图片")} disabled={pending || reading} onclick={()=>picker.click()}><Icon name="upload"/></button>
      <textarea bind:this={composer} aria-label={tr("向画布助教提问")} placeholder={turns.length?tr("继续追问…"):tr("想问这张画布什么？")} rows="1" maxlength="2000" bind:value={question} onkeydown={enter}></textarea>
      <button class="send" aria-label={tr("发送提问")} disabled={restoring || !image || (!question.trim() && !attachment) || pending || applying || reading || closing}><span aria-hidden="true">↑</span></button>
    </form></footer>
    {/if}
  {/snippet}
</AssistantFrame>
<style>
  .move-chat{min-width:0;width:auto;justify-content:start;display:flex;gap:9px;align-items:center;touch-action:none;cursor:grab;padding:0 4px;border-radius:8px;user-select:none}.move-chat:active{cursor:grabbing}.move-chat img{pointer-events:none}
  header{display:flex;align-items:center;gap:9px;min-height:56px;padding:6px 10px 6px 16px;border-bottom:1px solid #474d5719;touch-action:none;cursor:grab;user-select:none}
  header:active{cursor:grabbing}
  header img{width:44px;height:34px;object-fit:contain;border:1px solid #51453428;border-radius:6px;background:#f6f7f9}
  .context,.status{font-size:13px;color:var(--write-muted,#515863)}.context{font-weight:550}.status{font-size:12px}
  header .status:not(:empty)::before{content:'';display:inline-block;width:6px;height:6px;border-radius:50%;margin:0 6px 1px 2px;background:#406b83}
  .header-actions{display:flex;align-items:center;gap:4px;margin-left:auto}
  .history-toggle{width:auto;white-space:nowrap;padding:0 10px;font-size:13px;color:var(--write-text,#51453d)}
  .body{flex:1;min-height:0;overflow:auto;overscroll-behavior:contain;padding:6px 20px 12px;scrollbar-width:thin}
  .answer,.question{white-space:pre-wrap;overflow-wrap:anywhere;line-height:1.65;font-size:15px;user-select:text;margin:10px 0 18px}.question{margin-left:auto;width:fit-content;max-width:88%;background:var(--tutor-message,#eee5da);color:var(--write-text,#4c4039);border-radius:14px 14px 4px 14px;padding:7px 12px}
  .read{display:inline-flex;gap:8px;min-height:40px;height:auto;padding:8px 14px;border:1px solid #68574434;color:var(--tutor-action,#744238);font-size:14px}
  .scope,.sources{display:flex;align-items:center;gap:5px;color:var(--write-muted,#645e54);font-size:12px;line-height:1.4}
  .scope{cursor:pointer;min-height:28px;margin:0 3px 3px}
  .scope input{width:16px;height:16px;min-width:16px;accent-color:var(--tutor-action,#744238)}
  .sources{flex-wrap:wrap;overflow-wrap:anywhere}
  .source{min-width:0;min-height:28px;height:auto;display:block;max-width:100%;text-overflow:ellipsis;white-space:nowrap;overflow:hidden;padding:4px 9px;background:var(--tutor-message,#eee5da);color:var(--tutor-action,#744238)}
  .edit-preview{margin:10px 0 16px;border-inline-start:2px solid var(--tutor-action,#744238);padding:0 10px;white-space:pre-wrap;overflow-wrap:anywhere;font-size:14px;line-height:1.55;user-select:text}
  .back{margin:6px 0}
  .history-list{list-style:none;margin:0;padding:0}
  .history-list li{display:flex;align-items:center;border-bottom:1px solid #474d5719;gap:6px}
  .history-entry{flex:1;display:grid;align-content:center;justify-items:start;gap:4px;min-width:0;height:auto;min-height:62px;padding:8px;text-align:left}
  .history-entry span{max-width:100%;overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
  .history-entry time{font-size:12px;color:var(--write-muted,#515863)}
  .history-delete{flex:none;color:var(--tutor-action,#744238)}
  .output{display:block;max-width:100%;height:auto;border:1px solid #47545c26;border-radius:6px;margin:6px 0}
  .actions,.attachment{display:flex;align-items:center;gap:6px;flex-wrap:wrap}
  .actions{margin:-6px 0 16px}.actions .read{font-size:13px}
  .attachment{justify-content:space-between;flex-wrap:nowrap;font-size:13px;padding:0 4px 4px}
  .attachment span{overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
  .attachment button{flex:none;width:32px;height:32px}
  footer{padding:8px 12px 12px}
  form{display:flex;align-items:center;gap:6px;background:var(--tutor-compose,#fffdfae6);border:1px solid #5c49382e;border-radius:19px;padding:4px 5px 4px 12px}form:focus-within{outline:2px solid #96685966}
  textarea{min-width:0;flex:1;border:0;background:transparent;font:inherit;font-size:16px;line-height:1.5;color:inherit;resize:none;outline:none}.send{background:#343d46;color:white;width:38px;min-width:38px;height:38px;border-radius:15px;font:24px/1 sans-serif}
</style>
