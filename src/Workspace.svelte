<script lang="ts">
  import {tr} from './i18n';
  import {offlineFiles} from './offline';
  import { onMount, tick } from 'svelte';
  import App from './App.svelte';
  import {finishDiagnostics} from './render/diagnostics';
  import type { settingsBoard } from './SettingsBoard';
  import { createBoard, listBoards, openBoards, titleBoard } from './storage';
  import type { DocumentItem } from './documents';
  import {deletePersonal,keepRecovery,request} from './personal-store';

  import {activeSubject,scoped,googleLogin,api,type Role} from './access';
  import {DriveSync} from './drive-sync';
  import {copyLegacy,legacyAvailable} from './legacy-boards';
  import {journalPath,settingsPath,workspacePath} from './routes';
  let {role,logout,driveGranted,authResult}:{role:Role;logout:()=>Promise<void>;driveGranted:boolean;authResult:string}=$props();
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
  async function migrate(){
    if(!catalog)throw Error('本机存储未能打开');
    const id=await copyLegacy(catalog);await refresh();legacy=false;
    channel?.postMessage('created');if(id)select(id);
  }
  const entryPath=location.pathname;
  const activeKey=scoped('miles-write-active-board');
  const tutorialKey=scoped('miles-write-tutorial-seen');
  let tutorial=$state(false);
  let restoreFocus:HTMLElement|undefined;
  function openTutorial(){
    if(document.activeElement instanceof HTMLElement)restoreFocus=document.activeElement;
    tutorial=true;
  }
  function closeTutorial(){
    try{localStorage.setItem(tutorialKey,'yes');}catch{}
    tutorial=false;
    const target=restoreFocus;
    restoreFocus=undefined;
    requestAnimationFrame(()=>{
      if(target?.isConnected)target.focus({preventScroll:true});
    });
  }
  function mountTutorial(host:HTMLElement){
    let mounted=true, destroy:(()=>void)|undefined;
    void import('./Tutorial').then(module=>{
      if(mounted)destroy=module.mountTutorial(host,closeTutorial);
    }).catch(()=>{if(mounted)tutorial=false;});
    return {destroy:()=>{mounted=false;destroy?.();}};
  }
  let view=$state<number|'settings'>(1), lastPersonal=$state(1), boards=$state<number[]>([1]), ready=$state(false), initialDoc=$state('');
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
    boards=list.ids;titles=list.titles;recovery=list.recovery;
    if(!boards.includes(lastPersonal)){
      lastPersonal=boards[0] ?? 0;
      try{
        if(lastPersonal)localStorage.setItem(activeKey,String(lastPersonal));
        else localStorage.removeItem(activeKey);
      }catch{}
    }
    if(typeof view==='number' && view>0 && !boards.includes(view))select(lastPersonal || 'settings');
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
  function select(id:number|'settings',doc=''){
    if(id!==view && typeof view==='number' && view>0){
      const backend=document.querySelector<HTMLCanvasElement>('canvas.paper.ready')?.dataset.renderer;
      if(backend)document.documentElement.dataset.lastPaper=backend;
      finishDiagnostics();
    }
    initialDoc=doc;view=id;
    const personal=typeof id==='number' && id>0;
    if(personal){
      lastPersonal=id;
      try{localStorage.setItem(activeKey,String(id));}catch{}
    }
    const url=new URL(location.href);
    if(url.pathname===settingsPath && id!=='settings')url.hash='';
    url.pathname=id==='settings'?settingsPath:personal?workspacePath:journalPath;
    history.replaceState(null,'',url);
    document.title=tr(id==='settings'?'设置 · Miles':id===0?'画布更新记录 · Miles':'手写画布 · Miles');
  }
  const settingsModule=()=>import('./SettingsBoard');
  let finishSettingsMount=()=>{};
  let movingToSettings=false;
  let fallbackMotion=$state<'enter'|'leave'>();
  async function navigate(id:number|'settings'){
    if(movingToSettings || view===id)return;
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
    settings?.render({google,autoNaming,setNaming,revoking:awaitingRevoke,retryRevoke:revoke,online:role!=='offline',enabled,legacy,status:cloudStatus,
      keep:async id=>{if(catalog){await keepRecovery(catalog,id);await refresh();channel?.postMessage('created');}},
      boards:boards.map(id=>({id,recovery:recovery.includes(id),name:titles[id] || '',current:id===lastPersonal})),rename:(id,title)=>renameBoard(id,title,true),
      remove:deleteBoard,create:()=>create(),toggle:toggleDrive,migrate,logout,openJournal:()=>select(0),
      tutorial:openTutorial,ready:()=>finishSettingsMount(),back:lastPersonal?()=>void navigate(lastPersonal):undefined});
  });
  async function create(doc?:DocumentItem){
    if(!catalog)throw Error(tr("无法保存新画板，请检查浏览器存储空间"));
    const id=await createBoard(catalog,doc);
    boards=[...new Set([...boards,id])].sort((a,b)=>a-b);
    channel?.postMessage('created');
    select(id,doc?.id);
  }
  async function isFirstBoard(){
    if(entryPath!==workspacePath || !catalog || boards.length!==1 || boards[0]!==1 || titles[1])return false;
    if(localStorage.getItem(tutorialKey) || localStorage.getItem(activeKey) || localStorage.getItem(scoped('miles-write-view-v1-1')))
      return false;
    return !(await request(catalog.transaction('strokes').objectStore('strokes').count()));
  }
  onMount(()=>{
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
        if('BroadcastChannel' in window){
          channel=new BroadcastChannel(scoped('miles-write-boards'));channel.onmessage=e=>{
            if(e.data instanceof Map)downloaded(e.data);
            else{update();if(e.data==='downloaded')window.dispatchEvent(new Event('write-cloud-applied'));}
          };
        }
        window.addEventListener('focus',update);
        const last=Number(localStorage.getItem(activeKey));
        if(Number.isSafeInteger(last) && last>0)lastPersonal=last;
        await refresh();
        if(boards.includes(lastPersonal))view=lastPersonal;
        if(google){
          if(authResult==='drive' && driveGranted && sessionStorage.getItem(enabledKey)==='consented')localStorage.setItem(enabledKey,'yes');
          sessionStorage.removeItem(enabledKey);
          if(authResult==='login-drive' && driveGranted && localStorage.getItem(removalKey)==='done')localStorage.removeItem(removalKey);
          if(localStorage.getItem(enabledKey)!=='no'){
            if(authResult==='login-drive' && driveGranted)localStorage.setItem(enabledKey,'yes');
            if(authResult==='login-local')localStorage.setItem(enabledKey,'local');
          }
          configure();
          if(errorMessages[authResult])cloudStatus=errorMessages[authResult];
          if(authResult)history.replaceState(null,'',location.pathname+(entryPath===settingsPath?'#account':''));
          void legacyAvailable(catalog).then(value=>legacy=value).catch(()=>{});
        }
      }catch{/* The original notebook remains usable if the board list cannot be opened. */}
      if(entryPath===settingsPath)select('settings');
      if(entryPath===journalPath)select(0);
      try{const first=await isFirstBoard();if(!gone)tutorial=first;}catch{}
      if(!gone)ready=true;
    })();
    return ()=>{gone=true;navigator.serviceWorker?.removeEventListener('controllerchange',prepareOffline);
      window.removeEventListener('online',prepareOffline);window.removeEventListener('online',revoke);drive?.stop();window.removeEventListener('storage',settings);window.removeEventListener('focus',update);channel?.close();catalog?.close();};
  });
</script>
{#if ready}
  <div class="workspace" class:settings-enter={fallbackMotion==='enter'} class:settings-leave={fallbackMotion==='leave'}>
  {#if view==='settings'}
    <main class="settings-board" aria-label={tr('设置')} inert={tutorial} aria-hidden={tutorial || undefined} use:mountSettings></main>
  {:else if !tutorial}
    {#key view}<App autoNaming={autoNaming && !recovery.includes(view)} cloudStatus={recovery.includes(view)?tr('恢复副本仅存本机，请到设置的画板页处理'):cloudStatus} {enabled} {google} {titles} {renameBoard} {role} board={view} {boards} {initialDoc} selectBoard={navigate} createBoard={create}/>{/key}
  {/if}
  </div>
  {#if tutorial}
    <main class="tutorial-screen" aria-label={tr('入门教程')} use:mountTutorial></main>
  {/if}
{/if}
