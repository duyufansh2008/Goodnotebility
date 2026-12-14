<script lang="ts">
  import {onDestroy,tick} from 'svelte';
  import {tr} from '../locales/i18n';
  import {glass} from '../components/glass';
  import {download,type DocumentItem} from '../documents/documents';
  import {readData,fileBytes} from '../documents/local-media';
  import {newId,type Camera,type Box} from '../ink/ink';
  import {Capture,thumbnail} from './capture';
  import {Recognition,installed,removeModel,summarize} from './recognition';
  import {voicePrefix,bins,clock,type Cue,type VoiceNote} from './recording';

  let {camera,documents,save,notice,inkBox,active=$bindable(false)}:{
    camera:Camera;documents:DocumentItem[];save:(item:DocumentItem,prior?:DocumentItem)=>void;
    notice:(message:string)=>void;inkBox:(id:string)=>Box|undefined;active:boolean;
  }=$props();
  let visible=$state(false),id=$state(''),menu=$state(false),expanded=$state(false),compact=$state(false);
  let time=$state(0),paused=$state(false),playing=$state(false),rate=$state(1);
  let peaks=$state.raw<number[]>([]),capture=$state.raw<Capture>(),player=$state.raw<HTMLAudioElement>();
  let busy=$state(''),caption=$state(''),live=$state(false),ready=$state(false),search=$state('');
  let pending=$state.raw<Recognition>(),list=$state<HTMLElement>(),destroyed=false;
  let anchor:{x:number;y:number;zoom:number};
  let audio:Blob|undefined,url='',job=0;
  const doc=$derived(documents.find(item=>item.id===id));
  const voice=$derived(doc?.voice);
  const bars=$derived(bins(voice?.peaks??peaks,64));
  const rows=$derived(voice?.rows??[]);
  function atTime(items:{time:number}[],time:number){
    let lo=0,hi=items.length;
    while(lo<hi){
      const index=(lo+hi)>>>1;
      if(items[index].time<=time)lo=index+1;else hi=index;
    }
    return lo-1;
  }
  const current=$derived(atTime(rows,time));
  const activeInk=$derived.by(()=>{
    if(!voice || !playing)return;
    const mark=voice.ink[atTime(voice.ink,time)];
    if(mark && time-mark.time<3)return inkBox(mark.id);
  });
  $effect(()=>{
    if(id && !doc)close();
  });
  $effect(()=>{
    if(expanded && playing && !search && current>=0){
      list?.querySelector('[data-row="'+current+'"]')?.scrollIntoView({block:'nearest'});
    }
  });
  function releasePlayer(){
    if(player){player.onpause=player.onplay=player.ontimeupdate=player.onerror=null;player.pause();player.removeAttribute('src');}
    if(url)URL.revokeObjectURL(url);
    player=undefined;audio=undefined;url='';playing=false;
  }
  function cancel(){
    job++;pending?.cancel();pending=undefined;busy='';caption='';
  }
  function close(){
    if(active)return;
    cancel();releasePlayer();visible=menu=expanded=compact=false;id='';search='';time=0;
  }
  onDestroy(()=>{destroyed=true;cancel();capture?.close();releasePlayer();});
  export function toggle(){
    if(active){compact=!compact;return;}
    if(visible && !id){close();return;}
    close();visible=true;
    void installed().then(value=>ready=value).catch(()=>ready=false);
  }
  export function markStroke(strokeId:string){
    if(capture && !paused && !busy && capture.ink.length<100000)capture.ink.push({id:strokeId,time:capture.time});
  }
  export function replayAt(x:number,y:number){
    if(!voice || !visible || active)return false;
    for(let i=voice.ink.length-1;i>=0;i--){
      const mark=voice.ink[i],box=inkBox(mark.id);
      if(box && x>=box.x && y>=box.y && x<=box.right && y<=box.bottom){
        seek(mark.time-3,true);return true;
      }
    }
    return false;
  }
  export function open(item:DocumentItem,autoplay=false){
    if(active || !item.voice || !item.original)return;
    if(id===item.id){if(autoplay)play();return;}
    close();
    id=item.id;visible=true;expanded=!!item.voice.rows.length;
    audio=new Blob([fileBytes(item.original)],{type:item.voice.mime});
    url=URL.createObjectURL(audio);
    const element=player=new Audio(url);
    element.playbackRate=rate;
    element.ontimeupdate=()=>time=element.currentTime;
    element.onplay=()=>playing=true;
    element.onpause=()=>playing=false;
    element.onerror=()=>notice(tr('浏览器无法播放此录音，请导出音频'));
    if(autoplay)play();
    void installed().then(value=>ready=value).catch(()=>ready=false);
  }
  function play(){
    if(!player)return;
    if(!player.paused)player.pause();
    else void player.play().catch(()=>notice(tr('浏览器无法播放此录音，请导出音频')));
  }
  function seek(seconds:number,start=false){
    if(!player || !voice)return;
    time=Math.min(voice.duration,Math.max(0,seconds));player.currentTime=time;
    if(start && player.paused)play();
  }
  function changeSpeed(){
    const speeds=[1,1.25,1.5,2,.75];
    rate=speeds[(speeds.indexOf(rate)+1)%speeds.length];
    if(player)player.playbackRate=rate;
  }
  async function prepare(){
    const currentJob=job;
    const rec=pending=new Recognition();
    await rec.start(value=>{if(job===currentJob)caption=value;});
    if(currentJob!==job)throw Error();
    caption='';ready=true;
    return rec;
  }
  async function install(){
    if(busy)return;
    busy=tr('正在加载语音包');
    const task=job;
    try{await prepare();}
    catch{if(job===task)notice(tr('语音包加载失败，请检查网络和可用空间'));}
    finally{if(task===job)cancel();}
  }
  async function start(){
    if(busy || active)return;
    const count=documents.filter(d=>d.voice && d.x>=camera.x && d.x<camera.x+window.innerWidth/camera.zoom &&
      d.y>=camera.y && d.y<camera.y+window.innerHeight/camera.zoom).length;
    anchor={...camera,y:camera.y+((count*85)%Math.max(85,window.innerHeight-220))/camera.zoom};active=true;busy=tr('正在准备录音');peaks=[];time=0;paused=false;
    const task=job,input=capture=new Capture();
    try{
      const recognizer=live?await prepare():undefined;
      if(destroyed || task!==job)return;
      await input.begin((t,b)=>{time=t;peaks=b;},()=>void stop(),
        recognizer?(samples,rate)=>recognizer.feed(samples,rate):undefined);
      if(task===job)busy='';
    }catch{
      input.close();
      if(task!==job)return;
      capture=undefined;cancel();active=false;
      if(!destroyed)notice(tr('无法启动录音，请检查麦克风权限或关闭实时字幕'));
    }
  }
  function cancelStart(){
    capture?.close();capture=undefined;active=false;compact=false;cancel();
  }
  async function stop(){
    const input=capture;
    if(!input || busy)return;
    busy=tr('正在保存录音');
    let result:Awaited<ReturnType<Capture['finish']>>|undefined;
    try{
      result=await input.finish();
      const {blob,voice}=result;
      if(!blob.size || destroyed)throw Error();
      const original=await readData(blob.slice(0,blob.size,'application/octet-stream'));
      const width=Math.min(340,window.innerWidth-36);
      const item:DocumentItem={id:voicePrefix+newId(),tool:'document',kind:'recording',
        name:tr('录音')+' · '+new Date().toLocaleTimeString(),voice,original,
        x:anchor.x+18/anchor.zoom,y:anchor.y+100/anchor.zoom,
        pages:[{width:width/anchor.zoom,height:width*70/340/anchor.zoom,image:thumbnail(voice)}]};
      if(destroyed)return;
      save(item);
      if(pending){
        try{
          const rows=await pending.finish();
          if(rows.length && !destroyed)save({...item,voice:{...voice,rows:fit(rows,voice.duration)}},item);
        }catch{if(!destroyed)notice(tr('录音已保存，请稍后重新转写'));}
      }
      active=false;
      await tick();
      const stored=documents.find(d=>d.id===item.id);
      if(stored && !destroyed)open(stored);
    }catch{
      if(!destroyed){
        if(result?.blob.size)exportAudio(result.blob);
        notice(tr('录音未能保存到画板，请检查下载和可用空间'));
      }
    }finally{input.close();capture=undefined;active=false;cancel();}
  }
  function fit(rows:Cue[],duration:number){
    return rows.map(row=>({...row,time:Math.min(row.time,duration)}));
  }
  function update(prior:DocumentItem,voice:VoiceNote){
    if(destroyed || doc!==prior)throw Error();
    save({...prior,voice},prior);
  }
  async function convert(summary:boolean){
    const prior=doc,clip=audio;
    if(!prior?.voice || busy || !clip)return;
    if(!prior.voice.rows.length && !ready && !confirm(tr('下载 X-ASR 中英语音包（约 169 MB）并在本机转写？')))return;
    menu=false;expanded=true;search='';
    const task=job;
    let item=prior;
    let note=prior.voice;
    try{
      if(!note.rows.length){
        busy=tr('正在加载语音包');
        const recognizer=await prepare();
        busy=tr('正在转写');
        const rows=await recognizer.fromFile(clip,p=>{if(task===job)busy=tr('正在转写')+' · '+p+'%';});
        if(task!==job)return;
        if(!rows.length){notice(tr('没有识别到语音'));return;}
        note={...note,rows:fit(rows,note.duration)};
        update(prior,note);
        await tick();
        if(!doc || doc.voice!==note || task!==job)return;
        item=doc;
      }
      if(summary){
        busy=tr('正在本机总结');
        const result=await summarize(note.rows);
        if(task===job)update(item,{...note,...result});
      }
    }catch{if(task===job)notice(tr('本机处理失败，原录音仍保留'));}
    finally{if(task===job)cancel();}
  }
  function correct(index:number){
    if(!doc || !voice)return;
    const text=prompt(tr('校对文稿'),rows[index].text)?.trim();
    if(!text || text===rows[index].text)return;
    update(doc,{...voice,summary:undefined,extract:undefined,rows:rows.map((row,i)=>i===index?{...row,text:text.slice(0,4000)}:row)});
  }
  function exportAudio(blob:Blob){
    download(blob,'Goodnotebility-'+Date.now()+'.'+(blob.type==='audio/mp4'?'m4a':blob.type.split('/')[1]));
  }
  function exportText(){
    const contents=[...(voice?.summary??[]),...rows].map(row=>clock(row.time)+'  '+row.text).join('\n');
    download(new Blob([contents],{type:'text/plain;charset=utf-8'}),'Goodnotebility-'+Date.now()+'.txt');
  }
  function suspend(){
    if(document.hidden && capture && !paused && !busy){capture.pause();paused=true;}
  }
</script>
<svelte:document onvisibilitychange={suspend}/>
{#if activeInk}
  <div class="ink-time" aria-hidden="true" style:left={(activeInk.x-camera.x)*camera.zoom-4+'px'} style:top={(activeInk.y-camera.y)*camera.zoom-4+'px'}
    style:width={(activeInk.right-activeInk.x)*camera.zoom+8+'px'} style:height={(activeInk.bottom-activeInk.y)*camera.zoom+8+'px'}></div>
{/if}
{#if visible}
  <section class="voice material" use:glass data-glass-popup class:compact aria-label={tr('录音')}>
    {#if !compact}
      <header>
        <strong>{doc?.name??(active && paused?tr('录音已暂停'):tr('录音'))}</strong>
        {#if active}
          <button aria-label={tr('收起')} onclick={()=>compact=true}>−</button>
        {:else}
          {#if voice}<button disabled={!!busy} class="dots" aria-label={tr('更多操作')} aria-expanded={menu} onclick={()=>menu=!menu}>•••</button>{/if}
          <button aria-label={tr('关闭')} onclick={close}>×</button>
        {/if}
      </header>
    {/if}
    {#if active || voice}
      <div class="wave" class:hot={active && !paused}>
        {#if compact}
          <button aria-label={tr('展开')} onclick={()=>compact=false}><span class="dot"></span></button>
        {:else}
          <div class="bars" aria-hidden="true">
            {#each bars as h,i}
              <i class:past={active || (i/bars.length)*(voice?.duration??0)<=time} style:height={Math.max(3,Math.round(h*34))+'px'}></i>
            {/each}
          </div>
          {#if voice}
            <input type="range" aria-label={tr('播放进度')} min="0" max={voice.duration} step=".05" value={time} oninput={e=>seek(+e.currentTarget.value)}/>
          {/if}
        {/if}
        <time>{clock(time)}{voice?' / '+clock(voice.duration):''}</time>
        {#if compact}<button aria-label={tr('停止录音')} disabled={!!busy} onclick={stop}><span class="stop"></span></button>{/if}
      </div>
      {#if !compact}
        <div class="transport">
          {#if active}
            <button disabled={!!busy} onclick={()=>{capture?.pause();paused=!paused;}}>{paused?tr('继续'):tr('暂停')}</button>
            <button class="end" aria-label={tr('停止录音')} disabled={!!busy} onclick={stop}><span class="stop"></span></button>
            <button disabled={!!busy} onclick={()=>{if(capture && capture.marks.length<10000){capture.marks.push(capture.time);notice(tr('已标记')+' · '+clock(capture.time));}}}>{tr('标记')}</button>
          {:else if voice}
            <button onclick={changeSpeed} aria-label={tr('播放速度')}>{rate}×</button>
            <button aria-label={tr('快退 10 秒')} onclick={()=>seek(time-10)}>↶ 10</button>
            <button class="play" aria-label={playing?tr('暂停'):tr('播放')} onclick={play}>
              <svg width="22" height="22" viewBox="0 0 22 22" fill="currentColor" aria-hidden="true">
                {#if playing}<path d="M5 3h4v16H5zM13 3h4v16h-4z"/>{:else}<path d="M6 3v16l13-8z"/>{/if}
              </svg>
            </button>
            <button aria-label={tr('快进 10 秒')} onclick={()=>seek(time+10)}>10 ↷</button>
            <button aria-expanded={expanded} aria-label={tr('文稿')} onclick={()=>{expanded=!expanded;menu=false;}}>{expanded?'⌃':'⌄'}</button>
          {/if}
        </div>
      {/if}
    {:else if !busy}
      <p>{tr('请先征得参与者同意。音频保存在本机。使用助教时，可关闭目录以阻止读取文稿。')}</p>
      <button class="start" onclick={start}><span class="dot"></span>{tr('开始录音')}</button>
      {#if ready}
        <label><input type="checkbox" bind:checked={live}/>{tr('实时字幕')} · X-ASR</label>
        <button class="muted" onclick={async()=>{await removeModel();ready=live=false;}}>{tr('移除语音包')}</button>
      {:else}
        <button class="muted" onclick={install}>{tr('下载中英实时字幕模型 · 169 MB')}</button>
      {/if}
    {/if}
    {#if !compact}
      {#if menu && voice}
        <nav>
          <button onclick={()=>void convert(false)} disabled={!!rows.length}>{tr('语音转文字')}</button>
          <button onclick={()=>void convert(true)}>{tr('总结录音')}</button>
          <button onclick={()=>audio && exportAudio(audio)}>{tr('导出音频')}</button>
          <button onclick={exportText} disabled={!rows.length}>{tr('导出文稿')}</button>
        </nav>
      {/if}
      {#if busy}<div class="status" role="status">{busy}{#if !active}<button onclick={cancel}>{tr('取消')}</button>{:else if busy===tr('正在准备录音')}<button onclick={cancelStart}>{tr('取消')}</button>{/if}</div>{/if}
      {#if caption}<p class="caption">{caption}</p>{/if}
      {#if voice && expanded && !menu}
        {#if voice.marks.length}
          <div class="marks">{#each voice.marks as mark}<button onclick={()=>seek(mark,true)}>⚑ {clock(mark)}</button>{/each}</div>
        {/if}
        {#if rows.length}
          <input class="search" type="search" aria-label={tr('搜索文稿')} placeholder={tr('搜索文稿')} bind:value={search}/>
          <div class="transcript" bind:this={list}>
            {#if voice.summary?.length && !search}
              <h3>{voice.extract?tr('原文摘录'):tr('录音总结')}</h3>
              {#each voice.summary as row}<button class="passage" onclick={()=>seek(row.time,true)}><time>{clock(row.time)}</time>{row.text}</button>{/each}
              <h3>{tr('文稿')}</h3>
            {/if}
            {#each rows as row,i}
              {#if !search || row.text.toLowerCase().includes(search.toLowerCase())}
                <div class="row" class:current={current===i} data-row={i}>
                  <button class="passage" onclick={()=>seek(row.time,true)}><time>{clock(row.time)}</time>{row.text}</button>
                  <button aria-label={tr('校对文稿')} disabled={!!busy} onclick={()=>correct(i)}>✎</button>
                </div>
              {/if}
            {/each}
          </div>
        {:else if !busy}
          <button class="muted" onclick={()=>void convert(false)}>{tr('语音转文字')}</button>
        {/if}
      {/if}
    {/if}
  </section>
{/if}

<style>
  .voice{position:absolute;z-index:5;top:max(78px,calc(env(safe-area-inset-top) + 72px));left:max(14px,env(safe-area-inset-left));width:min(362px,calc(100vw - 100px));padding:4px 14px 12px;color:var(--control-text,#17344f);font-size:14px;max-height:calc(100dvh - 164px);overflow:auto;overscroll-behavior:contain}
  .voice.compact{width:fit-content;padding:2px 6px}
  .ink-time{position:absolute;pointer-events:none;z-index:1;border-radius:10px;background:#ffc94354;outline:2px solid #f4a21b99}
  header,.wave,.bars,.transport,.row,label,.marks,.status{display:flex;align-items:center}
  header strong{flex:1;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;margin-left:5px}
  header button{font-size:22px}
  header .dots{font-size:12px;letter-spacing:2px}
  p{margin:4px 6px 12px;line-height:1.55}
  .muted,.status,.start,label{width:100%;justify-content:center;font-size:13px;gap:8px}
  label{min-height:44px}
  .muted,.status,.passage time,h3{color:var(--control-accent,#185fae)}
  .start{display:flex;background:#e0463215;font-size:15px;font-weight:600}
  .dot,.stop{width:14px;height:14px;border-radius:50%;background:#df392c}
  .stop{border-radius:3px}
  .wave{position:relative;gap:10px;min-height:42px;padding:0 4px;font-variant-numeric:tabular-nums;font-size:12px;font-weight:600}
  .wave input{position:absolute;left:0;width:100%;height:100%;opacity:0;cursor:pointer}
  .wave:focus-within{outline:2px solid #2181d1;border-radius:8px}
  .bars{flex:1;min-width:0;gap:2px;overflow:hidden}
  .bars i{flex:1;max-width:4px;background:#8c9eb67a;border-radius:3px}
  .bars i.past,.play{background:#196acd;color:white}
  .hot i.past{background:#dc4238}
  .transport{justify-content:space-around;font-weight:550;gap:2px}
  .transport .end{background:#e6433421}
  nav{display:grid;grid-template-columns:1fr 1fr;border-top:1px solid #6687a329;margin:8px 0 0}
  .marks{gap:6px;overflow:auto}
  .marks button{flex-shrink:0;padding:0 8px}
  .search{width:100%;height:36px;border:0;border-radius:14px;padding:0 12px;background:#7093b51a;color:inherit;margin:10px 0}
  .transcript{max-height:min(36dvh,350px);overflow:auto;overscroll-behavior:contain}
  .row{border-radius:13px}
  .current{background:#2687de24}
  .passage{display:flex;align-items:flex-start;text-align:left;gap:10px;flex:1;height:auto;min-height:44px;padding:9px;white-space:pre-line;line-height:1.55;overflow-wrap:anywhere}
  .passage time{font-variant-numeric:tabular-nums;font-size:12px;margin-top:2px}
  h3{font-size:13px;margin:8px}
  .caption{margin-top:9px;max-height:5em;overflow:auto}
  @media(max-height:430px){.voice{top:10px;max-height:calc(100dvh - 20px);left:74px;width:min(340px,calc(100vw - 160px))}}
</style>
