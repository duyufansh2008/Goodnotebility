<script lang="ts">
  import {onMount,tick} from 'svelte';
  import {MENU} from './vendor/liquid-glass/engine';
  import type {Anchor} from './ai-gesture';
  import AssistantMark from './AssistantMark.svelte';
  import Icon from './Icon.svelte';
  type Turn={question:string;answer:string};
  let {anchor,capture,auto,closed}:{anchor:Anchor;capture:Promise<string>;auto:boolean;closed:()=>void}=$props();
  let dialog:HTMLDialogElement,card:HTMLDivElement,lens:HTMLDivElement,scroll:HTMLDivElement;
  let question=$state(''),image=$state(''),turns=$state.raw<Turn[]>([]),pending=$state(false),error=$state(''),closing=$state(false);
  let current=$state(''),lastQuestion='',request:AbortController|undefined;
  let viewport=$state({x:0,y:0,w:innerWidth,h:innerHeight});
  const width=$derived(Math.min(448,viewport.w-24)),height=$derived(Math.min(500,viewport.h-24));
  const clamp=(n:number,a:number,b:number)=>Math.max(a,Math.min(b,n));
  const left=$derived(viewport.x+clamp(anchor.x+(anchor.x+width+30<=viewport.w?18:-width-18),12,viewport.w-width-12));
  const top=$derived(viewport.y+clamp(anchor.y-height*.4,12,viewport.h-height-12));
  const motion=()=>!matchMedia('(prefers-reduced-motion: reduce)').matches;
  function shape(open:boolean){
    if(!motion())return;
    const b=card.getBoundingClientRect(),half=25,from=[anchor.x-half,anchor.y-half,anchor.x+half,anchor.y+half];
    const to=[b.left,b.top,b.right,b.bottom];
    const frames=Array.from({length:25},(_,i)=>{
      const t=open?i/24:1-i/24,p=1-(1-t)**3;
      const e=from.map((v,j)=>{
        const leading=Math.abs(to[j]-v)>=Math.abs(to[(j+2)%4]-from[(j+2)%4]);
        const u=leading?1-(1-p)**MENU.lead:p**MENU.follow;
        return v+(to[j]-v)*u;
      });
      const w=e[2]-e[0],h=e[3]-e[1];
      return {left:e[0]+'px',top:e[1]+'px',width:w+'px',height:h+'px',
        borderRadius:Math.max(24,Math.min(w,h)*MENU.round*(1-clamp((p-MENU.roundFrom)/(MENU.roundUntil-MENU.roundFrom),0,1)))+'px'};
    });
    return lens.animate(frames,{duration:open?590:420,fill:'backwards'});
  }
  async function close(){
    if(closing)return;
    closing=true;request?.abort();
    const animation=shape(false);
    if(animation)await animation.finished.catch(()=>{});
    dialog.close();closed();
  }
  async function bottom(){await tick();if(scroll)scroll.scrollTop=scroll.scrollHeight;}
  async function ask(text:string){
    if(!image || pending || closing)return;
    current=text.trim();lastQuestion=current;question='';pending=true;error='';void bottom();
    const controller=new AbortController();request=controller;
    try{
      const history=turns.slice(-3).flatMap(t=>[{role:'user',content:t.question || '解释这张画布'},{role:'assistant',content:t.answer.slice(0,6000)}]);
      const response=await fetch('./api/ask',{method:'POST',headers:{'Content-Type':'application/json'},signal:controller.signal,
        body:JSON.stringify({image,question:current,history})});
      const data=await response.json().catch(()=>({}));
      if(!response.ok || typeof data.answer!=='string')throw Error(data.error || 'AI 服务暂时不可用');
      turns=[...turns,{question:current,answer:data.answer}];
    }catch(e){if(!controller.signal.aborted)error=navigator.onLine?(e instanceof TypeError?'未能连接 AI，请重试':(e as Error).message):'当前离线，联网后可重试';}
    finally{pending=false;current='';void bottom();}
  }
  function enter(e:KeyboardEvent){
    if(e.key==='Enter' && !e.shiftKey && !e.isComposing && e.keyCode!==229){e.preventDefault();if(question.trim())void ask(question);}
  }
  onMount(()=>{
    let alive=true;
    const v=window.visualViewport;
    const resize=()=>{viewport={x:v?.offsetLeft??0,y:v?.offsetTop??0,w:v?.width??innerWidth,h:v?.height??innerHeight};};
    resize();dialog.showModal();shape(true);
    v?.addEventListener('resize',resize);v?.addEventListener('scroll',resize);
    capture.then(result=>{if(alive && !closing){image=result;if(auto)void ask('');}}).catch(()=>{if(alive)error='当前画面读取失败，请关闭后再试';});
    return ()=>{alive=false;request?.abort();v?.removeEventListener('resize',resize);v?.removeEventListener('scroll',resize);};
  });
</script>
<dialog bind:this={dialog} aria-labelledby="write-ai-title" oncancel={e=>{e.preventDefault();void close();}}>
  <div bind:this={lens} class="lens" style:left={left+'px'} style:top={top+'px'} style:width={width+'px'} style:height={height+'px'}></div>
  {#if auto}<div class="burst" aria-hidden="true" style:left={anchor.x+'px'} style:top={anchor.y+'px'}><AssistantMark flower scatter/></div>{/if}
  <div class="card" class:closing bind:this={card} style:left={left+'px'} style:top={top+'px'} style:width={width+'px'} style:height={height+'px'}>
    <header><span class="mark"><AssistantMark/></span><div><h2 id="write-ai-title">画布助教</h2><small>OpenClaw · gpt-6.2-sol</small></div>
      <button aria-label="关闭画布助教" onclick={close}><Icon name="close"/></button></header>
    <div class="body" bind:this={scroll}>
      {#if image}<figure><img src={image} alt="本次提问使用的可见画布截图"/><figcaption>本次画面</figcaption></figure>{/if}
      <div role="log" aria-label="助教对话" aria-live="polite">
        {#each turns as turn}{#if turn.question}<p class="question">{turn.question}</p>{/if}<p class="answer">{turn.answer}</p>{/each}
        {#if pending}{#if current}<p class="question">{current}</p>{/if}<p class="status">正在读图…</p>{/if}
      </div>
      {#if error}<p class="status" role="alert">{error}</p>{#if image}<button class="read" onclick={()=>ask(lastQuestion)}>重试</button>{/if}
      {:else if !auto && !turns.length && !pending && image}<button class="read" onclick={()=>ask('')}>讲解当前画面 <span aria-hidden="true">↗</span></button>{/if}
    </div>
    <footer><form onsubmit={e=>{e.preventDefault();if(question.trim())void ask(question);}}>
      <textarea aria-label="向画布助教提问" placeholder={turns.length?'继续追问…':'想问这张画布什么？'} rows="1" maxlength="2000" bind:value={question} onkeydown={enter}></textarea>
      <button class="send" aria-label="发送提问" disabled={!image || !question.trim() || pending || closing}><span aria-hidden="true">↑</span></button>
    </form><small>提问时，当前画面将发送至 totokens.cc</small></footer>
  </div>
</dialog>
<style>
  dialog{position:fixed;inset:0;margin:0;padding:0;border:0;max-width:none;max-height:none;width:100%;height:100%;background:transparent;color:#302e2b;font:inherit;overflow:hidden}
  dialog::backdrop{background:#393b4020}
  .lens,.card{position:fixed;border-radius:24px}.lens{border:1px solid #fff9;background:linear-gradient(145deg,#fffdf6ed,#f7f6f2f0);box-shadow:inset 0 1px 1px white,inset 0 -1px 1px #a2a3a574,0 14px 66px #29262e30;backdrop-filter:blur(18px) saturate(1.25);-webkit-backdrop-filter:blur(18px) saturate(1.25)}
  .card{display:flex;flex-direction:column;overflow:hidden;animation:content .56s both}.closing{pointer-events:none;animation:leave .12s forwards}
  .burst{position:fixed;width:44px;height:44px;transform:translate(-50%,-50%);pointer-events:none;color:#493e39}
  header{display:flex;align-items:center;gap:9px;padding:14px 14px 12px 18px;border-bottom:1px solid #6857441c}.mark{width:35px;height:35px;border-radius:12px;background:#ecb9a538}
  h2{margin:0;font-size:17px;letter-spacing:.02em}small,figcaption,.status{font-size:12px;color:#665f57}header small{font-size:11px}header button{margin-left:auto}
  .body{flex:1;min-height:0;overflow:auto;overscroll-behavior:contain;padding:16px 22px;scrollbar-width:thin}
  figure{display:flex;align-items:center;gap:9px;margin:0 0 13px}figure img{width:66px;height:49px;object-fit:contain;border:1px solid #51453428;background:#f6f7f9;border-radius:6px}
  .answer,.question{white-space:pre-wrap;overflow-wrap:anywhere;line-height:1.65;font-size:15px;user-select:text;margin:10px 0 18px}.question{margin-left:auto;width:fit-content;max-width:88%;background:#eee5da;color:#4c4039;border-radius:14px 14px 4px 14px;padding:7px 12px}
  .read{display:inline-flex;gap:8px;min-height:40px;height:auto;padding:8px 14px;border:1px solid #68574434;color:#744238;font-size:14px}
  footer{padding:8px 14px 12px}footer small{display:block;font-size:10px;text-align:center;margin-top:6px}
  form{display:flex;align-items:center;gap:6px;background:#fffdfae6;border:1px solid #5c49382e;border-radius:19px;padding:4px 5px 4px 12px}form:focus-within{outline:2px solid #96685966}
  textarea{min-width:0;flex:1;border:0;background:transparent;font:inherit;font-size:16px;line-height:1.5;color:inherit;resize:none;outline:none}.send{background:#934d3d;color:white;width:38px;min-width:38px;height:38px;border-radius:15px;font:24px/1 sans-serif}
  @keyframes content{0%,35%{opacity:0;filter:blur(5px)}100%{opacity:1;filter:none}}@keyframes leave{to{opacity:0}}
  @media(prefers-reduced-motion:reduce){.card,.closing{animation:none}.burst{display:none}}
</style>
