<script lang="ts">
  import {plainControls} from "./glass-effects";
  import {tr} from './i18n';
  import { onMount, tick } from 'svelte';
  import App from './App.svelte';
  import {finishDiagnostics} from './render/diagnostics';
  import type { settingsBoard } from './SettingsBoard';
  import { createBoard, listBoards, openBoards, titleBoard } from './storage';
  import type { DocumentItem } from './documents';
  import {deletePersonal,request} from './personal-store';

  import {activeSubject,scoped,googleLogin,api,type Role} from './access';
  import {DriveSync} from './drive-sync';
  import {copyLegacy,legacyAvailable} from './legacy-boards';
  import {journalPath,settingsPath,workspacePath} from './routes';
  let {role,logout,driveGranted,authResult}:{role:Role;logout:()=>Promise<void>;driveGranted:boolean;authResult:string}=$props();
  const google=activeSubject()!=='admin', enabledKey=scoped('miles-write-drive-enabled');
  let enabled=$state(false),legacy=$state(false),cloudStatus=$state(tr('同步已关闭'));
  let drive:DriveSync|undefined;
  const errorMessages:Record<string,string>={permission:tr('尚未获得 Drive 权限'),cancelled:tr('已取消授权'),account:tr('授权账户与画板账户不同'),failed:tr('Google 授权未完成')};
  function remoteChanged(){
    void refresh().catch(()=>{});channel?.postMessage('downloaded');window.dispatchEvent(new Event('write-cloud-applied'));
  }
  function configure(){
    drive?.stop();drive=undefined;
    const preference=localStorage.getItem(enabledKey);
    enabled=google && driveGranted && preference!=='no' && preference!=='local';
    if(!enabled){
      cloudStatus=google && preference==='yes'?tr('请重新授权 Google Drive'):
        preference==='local'?tr('尚未获得 Drive 权限'):tr('同步已关闭');
      return;
    }
    if(catalog){drive=new DriveSync(catalog,activeSubject(),v=>cloudStatus=v,remoteChanged);drive.start();}
  }
  async function toggleDrive(value:boolean){
    if(value){sessionStorage.setItem(enabledKey,'consented');await googleLogin('drive');return;}
    localStorage.setItem(enabledKey,'no');configure();
    if(navigator.onLine)await api('drive-token','DELETE');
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
    boards=list.ids;titles=list.titles;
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
      if(plainControls || matchMedia('(prefers-reduced-motion: reduce)').matches){select(id);return;}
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
    settings?.render({google,online:role!=='offline',enabled,legacy,status:cloudStatus,
      boards:boards.map(id=>({id,name:titles[id] || '',current:id===lastPersonal})),rename:(id,title)=>renameBoard(id,title,true),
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
    const settings=(e:StorageEvent)=>{if(e.key===enabledKey)configure();};
    window.addEventListener('storage',settings);
    const update=()=>{void refresh().catch(()=>{});};
    (async()=>{
      try{
        catalog=await openBoards();
        if(gone){catalog.close();return;}
        if('BroadcastChannel' in window){
          channel=new BroadcastChannel(scoped('miles-write-boards'));channel.onmessage=e=>{update();if(e.data==='downloaded')window.dispatchEvent(new Event('write-cloud-applied'));};
        }
        window.addEventListener('focus',update);
        const last=Number(localStorage.getItem(activeKey));
        await refresh();
        if(boards.includes(last))view=lastPersonal=last;
        if(google){
          if(authResult==='drive' && driveGranted && sessionStorage.getItem(enabledKey)==='consented')localStorage.setItem(enabledKey,'yes');
          sessionStorage.removeItem(enabledKey);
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
    return ()=>{gone=true;drive?.stop();window.removeEventListener('storage',settings);window.removeEventListener('focus',update);channel?.close();catalog?.close();};
  });
</script>
{#if ready}
  <div class="workspace" class:settings-enter={fallbackMotion==='enter'} class:settings-leave={fallbackMotion==='leave'}>
  {#if view==='settings'}
    <main class="settings-board" aria-label={tr('设置')} inert={tutorial} aria-hidden={tutorial || undefined} use:mountSettings></main>
  {:else if !tutorial}
    {#key view}<App {cloudStatus} {enabled} {google} {titles} {renameBoard} {role} board={view} {boards} {initialDoc} selectBoard={navigate} createBoard={create}/>{/key}
  {/if}
  </div>
  {#if tutorial}
    <main class="tutorial-screen" aria-label={tr('入门教程')} use:mountTutorial></main>
  {/if}
{/if}
