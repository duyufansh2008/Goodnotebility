<script lang="ts">
  import {tr} from './i18n';
  import { onMount } from 'svelte';
  import App from './App.svelte';
  import type { settingsBoard } from './SettingsBoard';
  import { createBoard, listBoards, openBoards, titleBoard } from './storage';
  import type { DocumentItem } from './documents';

  import {activeSubject,scoped,googleLogin,api,type Role} from './access';
  import {request} from './personal-store';
  import {DriveSync} from './drive-sync';
  import {copyLegacy,legacyAvailable} from './legacy-boards';
  import {journalPath,settingsPath,workspacePath} from './routes';
  let {role,logout,driveGranted,authResult}:{role:Role;logout:()=>Promise<void>;driveGranted:boolean;authResult:string}=$props();
  const google=activeSubject()!=='admin', enabledKey=scoped('miles-write-drive-enabled');
  let enabled=$state(false),legacy=$state(false),cloudStatus=$state(tr('同步已关闭'));
  let drive:DriveSync|undefined;
  const errorMessages:Record<string,string>={permission:tr('尚未获得 Drive 权限'),cancelled:tr('已取消授权'),account:tr('授权账户与画板账户不同'),failed:tr('Google 授权未完成')};
  function remoteChanged(){
    void refresh();channel?.postMessage('downloaded');window.dispatchEvent(new Event('write-cloud-applied'));
  }
  function configure(){
    drive?.stop();drive=undefined;
    enabled=google && localStorage.getItem(enabledKey)==='yes';
    if(!enabled){cloudStatus=tr('同步已关闭');return;}
    if(!driveGranted){enabled=false;cloudStatus=tr('请重新授权 Google Drive');return;}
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
  let view=$state<number|'settings'>(1), lastPersonal=$state(1), boards=$state<number[]>([1]), ready=$state(false), initialDoc=$state('');
  let titles=$state<Record<number,string>>({});
  let catalog:IDBDatabase|undefined, channel:BroadcastChannel|undefined;
  async function refresh(){
    if(catalog){const list=await listBoards(catalog);boards=list.ids;titles=list.titles;}
  }
  async function renameBoard(id:number,title:string,manual=false){
    if(!catalog || id<=0)throw Error('本机存储未就绪');
    await titleBoard(catalog,id,title,manual);await refresh();channel?.postMessage('renamed');
  }
  function select(id:number|'settings',doc=''){
    initialDoc=doc;view=id;
    const personal=typeof id==='number' && id>0;
    if(personal){
      lastPersonal=id;
      try{localStorage.setItem(activeKey,String(id));}catch{}
    }
    const url=new URL(location.href);
    url.pathname=id==='settings'?settingsPath:personal?workspacePath:journalPath;
    history.replaceState(null,'',url);
    document.title=tr(id==='settings'?'设置 · Miles':id===0?'画布更新记录 · Miles':'手写画布 · Miles');
  }
  let settings=$state.raw<ReturnType<typeof settingsBoard>>();
  function mountSettings(host:HTMLElement){
    let mounted=true,control:ReturnType<typeof settingsBoard>|undefined;
    void import('./SettingsBoard').then(module=>{
      if(mounted)settings=control=module.settingsBoard(host);
    }).catch(()=>{
      if(!mounted)return;
      const back=document.createElement('a');
      back.href=workspacePath;back.textContent=tr('返回画板');host.append(back);
    });
    return {destroy:()=>{mounted=false;control?.destroy();settings=undefined;}};
  }
  $effect(()=>{
    const id=lastPersonal;
    settings?.render({google,online:role!=='offline',enabled,legacy,status:cloudStatus,
      title:titles[id] || tr('画板 ')+id, name:titles[id] || '', rename:title=>renameBoard(id,title,true),
      toggle:toggleDrive,migrate,logout,openJournal:()=>select(0),back:()=>select(id)});
  });
  async function create(doc?:DocumentItem){
    if(!catalog)throw Error(tr("无法保存新画板，请检查浏览器存储空间"));
    const id=await createBoard(catalog,doc);
    boards=[...new Set([...boards,id])].sort((a,b)=>a-b);
    channel?.postMessage('created');
    select(id,doc?.id);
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
        await refresh();
        if(google){
          if(authResult==='drive' && driveGranted && sessionStorage.getItem(enabledKey)==='consented')localStorage.setItem(enabledKey,'yes');
          sessionStorage.removeItem(enabledKey);
          // A new device can restore an already opted-in account immediately. A device
          // with local edits still needs explicit permission before it sends those edits.
          if(driveGranted && !localStorage.getItem(enabledKey) && !(await request(catalog.transaction('pending').objectStore('pending').count())))
            localStorage.setItem(enabledKey,'yes');
          configure();
          if(errorMessages[authResult])cloudStatus=errorMessages[authResult];
          if(authResult)history.replaceState(null,'',location.pathname);
          void legacyAvailable(catalog).then(value=>legacy=value).catch(()=>{});
        }
        const last=Number(localStorage.getItem(activeKey));
        if(boards.includes(last))view=lastPersonal=last;
      }catch{/* The original notebook remains usable if the board list cannot be opened. */}
      if(entryPath===settingsPath)select('settings');
      if(entryPath===journalPath)select(0);
      ready=true;
    })();
    return ()=>{gone=true;drive?.stop();window.removeEventListener('storage',settings);window.removeEventListener('focus',update);channel?.close();catalog?.close();};
  });
</script>
{#if ready}
  {#if view==='settings'}
    <main class="settings-board" aria-label={tr('设置')} use:mountSettings></main>
  {:else}
    {#key view}<App {cloudStatus} {enabled} {google} {titles} {renameBoard} {role} board={view} {boards} {initialDoc} selectBoard={select} createBoard={create}/>{/key}
  {/if}
{/if}
