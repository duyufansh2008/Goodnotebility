<script lang="ts">
  import {onMount,tick} from 'svelte';
  import {menuMotion} from './menu-motion';
  import {glass} from './glass';
  import type {Anchor} from './ai-gesture';
  import AssistantMark from './AssistantMark.svelte';
  import Icon from './Icon.svelte';
  import MathText from './MathText.svelte';
  import {readReply} from './assistant-stream';
  type Turn={question:string;answer:string};
  let {anchor,capture,auto,closed}:{anchor:Anchor;capture:Promise<string>;auto:boolean;closed:()=>void}=$props();
  let dialog:HTMLDialogElement,surface:HTMLDivElement,card:HTMLDivElement,trigger:HTMLDivElement,lens:HTMLDivElement,scroll:HTMLDivElement;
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
    if(!image || pending || closing)return;
    current=text.trim();lastQuestion=current;question='';partial='';phase='上传中';error='';void bottom();
    const controller=new AbortController();request=controller;
    let answer='',frame=0;
    function show(){
      frame=0;
      const follow=scroll.scrollHeight-scroll.scrollTop-scroll.clientHeight<48;
      partial=answer;
      if(follow)void bottom();
    }
    try{
      const history=turns.slice(-3).flatMap(t=>[{role:'user',content:t.question || '解释这张画布'},{role:'assistant',content:t.answer.slice(0,6000)}]);
      const response=await fetch('./api/ask',{method:'POST',headers:{'Content-Type':'application/json',Accept:'text/event-stream'},signal:controller.signal,
        body:JSON.stringify({image,question:current,history})});
      await readReply(response,()=>{phase='思考中';},text=>{
        phase='回答中';answer+=text;if(!frame)frame=requestAnimationFrame(show);
      });
      if(!answer.trim())throw Error('没有收到回答，请重试');
      const follow=scroll.scrollHeight-scroll.scrollTop-scroll.clientHeight<48;
      turns=[...turns,{question:current,answer}];current='';partial='';
      if(follow)void bottom();
    }catch(e){
      if(!controller.signal.aborted){
        partial=answer;error=navigator.onLine?(e instanceof TypeError?'连接已中断，请重试':(e as Error).message):'当前离线，联网后可重试';
      }
    }finally{cancelAnimationFrame(frame);phase='';request=undefined;}
  }
  function enter(e:KeyboardEvent){
    if(e.key==='Enter' && !e.shiftKey && !e.isComposing && e.keyCode!==229){e.preventDefault();if(question.trim())void ask(question);}
  }
  onMount(()=>{
    let alive=true;
    const v=window.visualViewport;
    const resize=()=>{viewport={x:v?.offsetLeft??0,y:v?.offsetTop??0,w:v?.width??innerWidth,h:v?.height??innerHeight};};
    resize();dialog.showModal();
    motion=menuMotion(surface,card,lens,trigger,()=>{dialog.close();closed();});motion.target(true);
    v?.addEventListener('resize',resize);v?.addEventListener('scroll',resize);
    capture.then(result=>{if(alive && !closing){image=result;if(auto)void ask('');}}).catch(()=>{if(alive)error='当前画面读取失败，请关闭后再试';});
    return ()=>{alive=false;motion.dispose();request?.abort();v?.removeEventListener('resize',resize);v?.removeEventListener('scroll',resize);};
  });
</script>
<dialog bind:this={dialog} aria-label="画布问答" oncancel={e=>{e.preventDefault();void close();}}>
  <div class="burst" bind:this={trigger} aria-hidden="true" style:left={anchor.x+'px'} style:top={anchor.y+'px'}>{#if auto}<AssistantMark scatter/>{/if}</div>
  <div class="surface" bind:this={surface} style:left={left+'px'} style:top={top+'px'} style:width={width+'px'} style:height={height+'px'}>
    <div class="lens menu-skin material" bind:this={lens} use:glass aria-hidden="true"></div>
    <div class="card" bind:this={card}>
    <header>
      {#if image}<img src={image} alt="本次提问使用的可见画布截图"/>{/if}
      <span class="context">{image?'本次画面':'当前画面'}</span>
      <span class="status" role="status" aria-atomic="true">{phase || (!image && !error?'正在截取…':'')}</span>
      <button aria-label="关闭画布助教" onclick={close}><Icon name="close"/></button>
    </header>
    <div class="body" bind:this={scroll}>
      <div role="log" aria-label="助教对话" aria-live="polite">
        {#each turns as turn}{#if turn.question}<p class="question"><MathText text={turn.question}/></p>{/if}<div class="answer"><MathText text={turn.answer}/></div>{/each}
      </div>
      {#if current}<p class="question"><MathText text={current}/></p>{/if}
      {#if partial}<div class="answer" aria-live="off"><MathText text={partial}/></div>{/if}
      {#if error}<p class="status" role="alert">{error}</p>{#if image}<button class="read" onclick={()=>ask(lastQuestion)}>重试</button>{/if}
      {:else if !auto && !turns.length && !pending && image}<button class="read" onclick={()=>ask('')}>讲解当前画面 <span aria-hidden="true">↗</span></button>{/if}
    </div>
    <footer><form onsubmit={e=>{e.preventDefault();if(question.trim())void ask(question);}}>
      <textarea aria-label="向画布助教提问" placeholder={turns.length?'继续追问…':'想问这张画布什么？'} rows="1" maxlength="2000" bind:value={question} onkeydown={enter}></textarea>
      <button class="send" aria-label="发送提问" disabled={!image || !question.trim() || pending || closing}><span aria-hidden="true">↑</span></button>
    </form></footer>
    </div>
  </div>
</dialog>
<style>
  dialog{position:fixed;inset:0;margin:0;padding:0;border:0;max-width:none;max-height:none;width:100%;height:100%;background:transparent;color:#302e2b;font:inherit;overflow:hidden}
  dialog::backdrop{background:#393b4020}
  .surface{position:fixed;isolation:isolate;border-radius:24px}
  .lens{pointer-events:none}
  .card{position:absolute;inset:0;border-radius:24px;display:flex;flex-direction:column;overflow:hidden;opacity:0}
  .card::before{content:'';position:absolute;inset:0;z-index:-1;border-radius:inherit;background:linear-gradient(145deg,#fffdf6ae,#f7f6f2b0)}
  .burst{position:fixed;z-index:1;width:50px;height:50px;transform:translate(-50%,-50%);pointer-events:none;color:#493e39}
  header{display:flex;align-items:center;gap:9px;min-height:56px;padding:6px 10px 6px 16px;border-bottom:1px solid #474d5719}
  header img{width:44px;height:34px;object-fit:contain;border:1px solid #51453428;border-radius:6px;background:#f6f7f9}
  .context,.status{font-size:13px;color:#515863}.context{font-weight:550}.status{font-size:12px}
  header .status:not(:empty)::before{content:'';display:inline-block;width:6px;height:6px;border-radius:50%;margin:0 6px 1px 2px;background:#406b83}
  header button{margin-left:auto}
  .body{flex:1;min-height:0;overflow:auto;overscroll-behavior:contain;padding:6px 20px 12px;scrollbar-width:thin}
  .answer,.question{white-space:pre-wrap;overflow-wrap:anywhere;line-height:1.65;font-size:15px;user-select:text;margin:10px 0 18px}.question{margin-left:auto;width:fit-content;max-width:88%;background:#eee5da;color:#4c4039;border-radius:14px 14px 4px 14px;padding:7px 12px}
  .read{display:inline-flex;gap:8px;min-height:40px;height:auto;padding:8px 14px;border:1px solid #68574434;color:#744238;font-size:14px}
  footer{padding:8px 12px 12px}
  form{display:flex;align-items:center;gap:6px;background:#fffdfae6;border:1px solid #5c49382e;border-radius:19px;padding:4px 5px 4px 12px}form:focus-within{outline:2px solid #96685966}
  textarea{min-width:0;flex:1;border:0;background:transparent;font:inherit;font-size:16px;line-height:1.5;color:inherit;resize:none;outline:none}.send{background:#343d46;color:white;width:38px;min-width:38px;height:38px;border-radius:15px;font:24px/1 sans-serif}
  @media(prefers-reduced-motion:reduce){.burst :global(svg){visibility:hidden}}
</style>
