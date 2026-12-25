<script lang="ts">
  import {tr} from '../locales/i18n';
  import {offlineFiles} from './offline';
  import { onMount, tick } from 'svelte';
  import Library from './Library.svelte';
  import {localSearch,off} from '../search/control';
  import type {Hit} from '../search/types';
  import type {Item} from '../ink/ink';
  import App from '../canvas/App.svelte';
  import {finishDiagnostics} from '../render/diagnostics';
  import type { settingsBoard } from '../settings/SettingsBoard';
  import { createBoard, listBoards, openBoards, titleBoard } from '../storage/storage';
  import type { DocumentItem } from '../documents/documents';
  import {deletePersonal,keepRecovery,request} from '../storage/personal-store';

  import {activeSubject,scoped,googleLogin,api,type Role} from './access';
  import {DriveSync} from '../sync/drive-sync';
  import {copyLegacy,legacyAvailable} from '../storage/legacy-boards';
  import {journalPath,settingsPath,workspacePath} from '../../shared/routes';
  let {role,logout,driveGranted,notesConnected,authResult}:{role:Role;logout:()=>Promise<void>;driveGranted:boolean;notesConnected:boolean;authResult:string}=$props();
  const google=activeSubject()!=='admin', enabledKey=scoped('miles-write-drive-enabled');
  let enabled=$state(false),legacy=$state(false),cloudStatus=$state(tr('同步已关闭'));
  const removalKey=scoped('miles-write-drive-removal');
  const namingKey=scoped('miles-write-ai-naming');
  let autoNaming=$state(false);
  function setNaming(value:boolean){
    localStorage.setItem(namingKey,value?'yes':'no');autoNaming=value;
  }
  let drive:DriveSync|undefined;
  let awaitingRevoke=$state(false);
  let revoking:Promise<void>|undefined;
  function revoke(){
    if(!google || localStorage.getItem(enabledKey)!=='no' || localStorage.getItem(removalKey)!=='pending' || !navigator.onLine)return;
    return revoking??=api('drive-token','DELETE').then(()=>{
      if(localStorage.getItem(enabledKey)!=='no')return;
      localStorage.setItem(removalKey,'done');configure();
    }).catch(()=>{
      if(localStorage.getItem(removalKey)==='pending')cloudStatus=tr('本机已暂停同步，服务器尚未确认移除授权，将在联网或重新打开时重试');
    }).finally(()=>{revoking=undefined;});
  }
  const errorMessages:Record<string,string>={permission:tr('尚未获得 Drive 权限'),cancelled:tr('已取消授权'),account:tr('授权账户与画板账户不同'),failed:tr('Google 授权未完成')};
  function downloaded(updates:Map<number,Set<string>>){
    void refresh().catch(()=>{});
    for(const id of updates.keys())search?.change(id);
    if(typeof view==='number' && view>0 && updates.has(view)){
      window.dispatchEvent(new CustomEvent('write-cloud-applied',{detail:[...updates.get(view)!]}));
    }
  }
  function remoteChanged(updates:Map<number,Set<string>>){
    channel?.postMessage(updates);downloaded(updates);
  }
  function configure(){
    drive?.stop();drive=undefined;
    const preference=localStorage.getItem(enabledKey);
    const removal=localStorage.getItem(removalKey);
    awaitingRevoke=google && preference==='no' && removal==='pending';
    if(awaitingRevoke){
      enabled=false;cloudStatus=tr('本机已暂停同步，服务器尚未确认移除授权，将在联网或重新打开时重试');
      void revoke();return;
    }
    enabled=google && driveGranted && !['local','no'].includes(preference || '');
    if(!enabled){
      cloudStatus=google && preference==='yes'?tr('请重新授权 Google Drive'):
        preference==='local'?tr('尚未获得 Drive 权限'):preference==='no' && removal==='done'?tr('同步已关闭，服务器已移除同步凭据'):tr('同步已关闭');
      return;
    }
    if(catalog){drive=new DriveSync(catalog,activeSubject(),v=>cloudStatus=v,remoteChanged);drive.start();}
  }
  async function toggleDrive(value:boolean){
    if(value){
      await revoking;
      if(localStorage.getItem(removalKey)==='pending')throw Error(tr('请先联网完成上次关闭同步的操作'));
      sessionStorage.setItem(enabledKey,'consented');await googleLogin('drive');return;}
    localStorage.setItem(enabledKey,'no');localStorage.setItem(removalKey,'pending');configure();
    await revoking;
  }
  let notesBusy=$state(false),notesStatus=$state(''),notesGranted=$state(false);
  const notesAbort=new AbortController();
  async function syncNotes(resumed=false){
    if(!google || !catalog || notesBusy || role==='offline')return;
    notesBusy=true;
    notesStatus=tr('正在检查 Google Drive 中的 Notability 备份…');
    try{
      const {importNotes}=await import('../sync/notability-drive');
      const result=await importNotes(catalog,text=>notesStatus=text,notesAbort.signal,resumed);
      if(!result)return;
      notesStatus=result;
      notesGranted=true;
      await refresh();
      channel?.postMessage('created');
    }catch(error){
      notesStatus=error instanceof Error?error.message:tr('同步失败，请重试');
    }finally{notesBusy=false;}
  }
  async function forgetNotes(){
    if(notesBusy)return;
    notesBusy=true;
    try{
      await api('notability-token','DELETE');
      notesGranted=false;
      notesStatus=tr('已断开 Notability 连接，已导入的画板仍然保留');
    }catch{notesStatus=tr('断开失败，请重试');}
    finally{notesBusy=false;}
  }
  async function migrate(){
    if(!catalog)throw Error('本机存储未能打开');
    const id=await copyLegacy(catalog);await refresh();legacy=false;
    channel?.postMessage('created');if(id)select(id);
  }
  const entryPath=location.pathname;
  const activeKey=scoped('miles-write-active-board');
  // An editor reload can restore its own board. A fresh visit or account change opens the library.
  const tabId=(()=>{
    try{
      const key=scoped('miles-write-tab');
      const value=sessionStorage.getItem(key) || crypto.randomUUID();
      sessionStorage.setItem(key,value);
      return value;
    }catch{return crypto.randomUUID();}
  })();
  const tutorialKey=scoped('miles-write-tutorial-seen');
  let tutorial=$state(false);
  let restoreFocus:HTMLElement|undefined;
  function openTutorial(trigger:HTMLElement){
    // WebKit can leave focus on the settings heading after a pointer click.
    restoreFocus=trigger;
    tutorial=true;
  }
  function closeTutorial(){
    try{localStorage.setItem(tutorialKey,'yes');}catch{}
    dismissTutorial();
  }
  function dismissTutorial(){
    tutorial=false;
    const target=restoreFocus;
    restoreFocus=undefined;
    requestAnimationFrame(()=>{
      if(!tutorial && target?.isConnected)target.focus({preventScroll:true});
    });
  }
  function mountTutorial(host:HTMLElement){
    let mounted=true, destroy:(()=>void)|undefined;
    void import('./Tutorial').then(module=>{
      if(mounted)destroy=module.mountTutorial(host,closeTutorial);
    }).catch(()=>{if(mounted)dismissTutorial();});
    return {destroy:()=>{mounted=false;destroy?.();}};
  }
  type View=number|'settings'|'home';
  let search=$state.raw<ReturnType<typeof localSearch>>();
  let status=$state.raw(off),target=$state.raw<Hit>();
  let returnView=$state<View>('home');
  let section='';
  let showTutorial=false;
  function open(id:number,hit?:Hit){
    if(!boards.includes(id))return;
    target=hit;
    if(showTutorial){tutorial=true;showTutorial=false;}
    select(id);
  }
  function changed(id:number,batch:[string,Item|null][]){
    if(!status.enabled)return;
    search?.change(id,batch);
    try{channel?.postMessage({edited:id});}catch{/* The board save already committed. */}
  }
  let view=$state<View>('home'), lastPersonal=$state(1), boards=$state<number[]>([1]), ready=$state(false), initialDoc=$state('');
  let recovery=$state<number[]>([]);
  let titles=$state<Record<number,string>>({});
  let catalog:IDBDatabase|undefined, channel:BroadcastChannel|undefined;
  async function refresh(){
    if(!catalog)return;
    const list=await listBoards(catalog);
    for(const id of boards){
      if(list.ids.includes(id))continue;
      try{
        for(const key of ['miles-write-view-v1-','miles-write-pending-name-','miles-write-board-chat-'])
          localStorage.removeItem(scoped(key+id));
      }catch{}
    }
    search?.catalog(list.ids,list.titles);
    boards=list.ids;titles=list.titles;recovery=list.recovery;
    if(!boards.includes(lastPersonal)){
      lastPersonal=boards[0] ?? 0;
      try{
        if(lastPersonal)localStorage.setItem(activeKey,String(lastPersonal));
        else localStorage.removeItem(activeKey);
      }catch{}
    }
    if(typeof view==='number' && view>0 && !boards.includes(view))select('home');
  }
  async function renameBoard(id:number,title:string,manual=false){
    if(!catalog || id<=0)throw Error('本机存储未就绪');
    await titleBoard(catalog,id,title,manual);await refresh();channel?.postMessage('renamed');
  }
  async function deleteBoard(id:number){
    if(!catalog || id<=0)throw Error(tr('当前画板不可用'));
    await deletePersonal(catalog,id);
    await refresh();
    channel?.postMessage('deleted');
  }
  function select(id:View,doc=''){
    if(id!==view && typeof view==='number' && view>0){
      const backend=document.querySelector<HTMLCanvasElement>('canvas.paper.ready')?.dataset.renderer;
      if(backend)document.documentElement.dataset.lastPaper=backend;
      finishDiagnostics();
    }
    if(id==='settings' && view!=='settings')returnView=view;
    if(typeof id!=='number' || target?.board!==id)target=undefined;
    initialDoc=doc;view=id;
    const personal=typeof id==='number' && id>0;
    if(personal){
      lastPersonal=id;
      try{localStorage.setItem(activeKey,String(id));}catch{}
    }
    const url=new URL(location.href);
    if(url.pathname===settingsPath && id!=='settings')url.hash='';
    url.pathname=id==='settings'?settingsPath:id===0?journalPath:workspacePath;
    if(id==='settings' && section)url.hash=section;
    section='';
    history.replaceState(personal?{board:id,tabId}:null,'',url);
    document.title=tr(id==='home'?'个人主页 · Goodnotebility':id==='settings'?'设置 · Goodnotebility':id===0?'画布更新记录 · Goodnotebility':'手写画布 · Goodnotebility');
  }
  const settingsModule=()=>import('../settings/SettingsBoard');
  let finishSettingsMount=()=>{};
  let movingToSettings=false;
  let fallbackMotion=$state<'enter'|'leave'>();
  async function navigate(id:View){
    if(view===id)return;
    if(movingToSettings)return;
    fallbackMotion=undefined;
    if(id!=='settings' && view!=='settings'){select(id);return;}
    movingToSettings=true;
    const entering=id==='settings';
    const motion=entering?'enter':'leave';
    try{
      if(entering)await settingsModule().catch(()=>{});
      if(matchMedia('(prefers-reduced-motion: reduce)').matches){select(id);return;}
      if(!document.startViewTransition){
        fallbackMotion=motion;
        select(id);
        return;
      }
      const root=document.documentElement;
      root.dataset.settingsTransition=motion;
      const transition=document.startViewTransition(async ()=>{
        const mounted=entering?new Promise<void>(resolve=>{finishSettingsMount=resolve;}):undefined;
        select(id);
        await tick();
        await mounted;
      });
      try{await transition.finished;}catch{}
      finally{delete root.dataset.settingsTransition;}
    }finally{movingToSettings=false;}
  }
  let settings=$state.raw<ReturnType<typeof settingsBoard>>();
  function mountSettings(host:HTMLElement){
    let mounted=true,control:ReturnType<typeof settingsBoard>|undefined;
    void settingsModule().then(module=>{
      if(mounted)settings=control=module.settingsBoard(host);
    }).catch(()=>{
      if(!mounted)return;
      const back=document.createElement('a');
      back.href=workspacePath;back.textContent=tr('返回画板');host.append(back);
      finishSettingsMount();
    });
    return {destroy:()=>{mounted=false;finishSettingsMount();control?.destroy();settings=undefined;}};
  }
  $effect(()=>{
    settings?.render({search:search?.actions,searchStatus:status,fromHome:returnView==='home',google,autoNaming,setNaming,revoking:awaitingRevoke,retryRevoke:revoke,online:role!=='offline',enabled,legacy,status:cloudStatus,
      keep:async id=>{if(catalog){await keepRecovery(catalog,id);await refresh();channel?.postMessage('created');}},
      boards:boards.map(id=>({id,recovery:recovery.includes(id),name:titles[id] || '',current:id===lastPersonal})),rename:(id,title)=>renameBoard(id,title,true),
      remove:deleteBoard,create:()=>create(),toggle:toggleDrive,migrate,logout,openJournal:()=>select(0),
      tutorial:openTutorial,ready:()=>finishSettingsMount(),back:()=>void navigate(typeof returnView==='number' && returnView>0 && !boards.includes(returnView)?'home':returnView)});
  });
  async function create(doc?:DocumentItem){
    if(!catalog)throw Error(tr("无法保存新画板，请检查浏览器存储空间"));
    const id=await createBoard(catalog,doc);
    boards=[...new Set([...boards,id])].sort((a,b)=>a-b);
    channel?.postMessage('created');
    search?.catalog(boards,titles);
    select(id,doc?.id);
  }
  async function isFirstBoard(){
    if(entryPath!==workspacePath || !catalog || boards.length!==1 || boards[0]!==1 || titles[1])return false;
    if(localStorage.getItem(tutorialKey) || localStorage.getItem(activeKey) || localStorage.getItem(scoped('miles-write-view-v1-1')))
      return false;
    return !(await request(catalog.transaction('strokes').objectStore('strokes').count()));
  }
  onMount(()=>{
    notesGranted=notesConnected;
    let gone=false;
    function prepareOffline(){
      if(!navigator.onLine || !navigator.serviceWorker?.controller)return;
      void offlineFiles('workspace').then(()=>window.dispatchEvent(new Event('write-offline-ready')));
    }
    prepareOffline();
    navigator.serviceWorker?.addEventListener('controllerchange',prepareOffline);
    window.addEventListener('online',prepareOffline);
    const readNaming=()=>{try{autoNaming=localStorage.getItem(namingKey)==='yes';}catch{autoNaming=false;}};
    readNaming();
    const settings=(e:StorageEvent)=>{if(e.key===enabledKey || e.key===removalKey)configure();if(e.key===namingKey)readNaming();};
    window.addEventListener('online',revoke);
    window.addEventListener('storage',settings);
    const update=()=>{void refresh().catch(()=>{});};
    (async()=>{
      try{
        catalog=await openBoards();
        if(gone){catalog.close();return;}
        search=localSearch(catalog,s=>status=s);
        if('BroadcastChannel' in window){
          channel=new BroadcastChannel(scoped('miles-write-boards'));channel.onmessage=e=>{
            if(e.data?.edited){search?.change(e.data.edited);return;}
            if(e.data instanceof Map)downloaded(e.data);
            else{update();if(e.data==='downloaded')window.dispatchEvent(new Event('write-cloud-applied'));}
          };
        }
        window.addEventListener('focus',update);
        const last=Number(localStorage.getItem(activeKey));
        if(Number.isSafeInteger(last) && last>0)lastPersonal=last;
        await refresh();
        if(!authResult && entryPath===workspacePath && history.state?.tabId===tabId && boards.includes(history.state?.board))view=history.state.board;
        if(view==='home')document.title=tr('个人主页 · Goodnotebility');
        if(google){
          if(authResult==='drive' && driveGranted && sessionStorage.getItem(enabledKey)==='consented')localStorage.setItem(enabledKey,'yes');
          sessionStorage.removeItem(enabledKey);
          if(authResult==='login-drive' && driveGranted && localStorage.getItem(removalKey)==='done')localStorage.removeItem(removalKey);
          if(localStorage.getItem(enabledKey)!=='no'){
            if(authResult==='login-drive' && driveGranted)localStorage.setItem(enabledKey,'yes');
            if(authResult==='login-local')localStorage.setItem(enabledKey,'local');
          }
          configure();
          if(authResult.startsWith('notes-'))notesStatus=errorMessages[authResult.slice(6)] || errorMessages.failed;
          if(authResult==='notability')void syncNotes(true);
          if(errorMessages[authResult])cloudStatus=errorMessages[authResult];
          if(authResult)history.replaceState(null,'',location.pathname+(entryPath===settingsPath?'#account':''));
          void legacyAvailable(catalog).then(value=>legacy=value).catch(()=>{});
        }
      }catch{/* The original notebook remains usable if the board list cannot be opened. */}
      if(entryPath===settingsPath)select('settings');
      if(entryPath===journalPath)select(0);
      try{showTutorial=await isFirstBoard();}catch{}
      if(!gone)ready=true;
    })();
    return ()=>{gone=true;notesAbort.abort();search?.dispose();navigator.serviceWorker?.removeEventListener('controllerchange',prepareOffline);
      window.removeEventListener('online',prepareOffline);window.removeEventListener('online',revoke);drive?.stop();window.removeEventListener('storage',settings);window.removeEventListener('focus',update);channel?.close();catalog?.close();};
  });
</script>
{#if ready}
  <div class="workspace" class:settings-enter={fallbackMotion==='enter'} class:settings-leave={fallbackMotion==='leave'}>
  {#if view==='settings'}
    <main class="settings-board" aria-label={tr('设置')} inert={tutorial} aria-hidden={tutorial || undefined} use:mountSettings></main>
  {:else if view==='home'}
    <Library notes={google && role!=='offline'?()=>syncNotes():undefined} {notesBusy} {notesStatus}
      forgetNotes={notesGranted?forgetNotes:undefined} sync={enabled?cloudStatus:''} {boards} {titles} {recovery} {create} {open} {status} search={search?.actions}
      settings={id=>{section=id??'';void navigate('settings');}}/>
  {:else if !tutorial}
    {#key view}<App hit={target} {changed} search={status.enabled?search?.actions:undefined} autoNaming={autoNaming && !recovery.includes(view)} cloudStatus={recovery.includes(view)?tr('恢复副本仅存本机，请到设置的画板页处理'):cloudStatus} {enabled} {google} {titles} {renameBoard} {role} board={view} {boards} {initialDoc} selectBoard={navigate} createBoard={create}/>{/key}
  {/if}
  </div>
  {#if tutorial}
    <main class="tutorial-screen" aria-label={tr('入门教程')} use:mountTutorial></main>
  {/if}
{/if}
