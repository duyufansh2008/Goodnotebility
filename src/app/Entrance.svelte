<script lang="ts">
  import {tr} from "../locales/i18n";
  import { onMount } from 'svelte';
  import { currentSession, signOut, receiptKey, type Session } from './access';

  import Home from './Home.svelte';
  import {isHome} from '../../shared/routes';
  import '../canvas/write.css';
  const admin=location.pathname.endsWith('/admin.html');
  const home=isHome(location.pathname);
  const result=new URL(location.href).searchParams.get('google');
  const errors:Record<string,string>={cancelled:tr('已取消 Google 授权'),account:tr('请选择当前登录的 Google 账户'),permission:tr('尚未授予 Drive 应用数据权限'),failed:tr('Google 授权未完成，请重试')};
  let ready=$state(false),session=$state<Session>({role:null});
  function mountLogin(host:HTMLElement){
    let active=true,ui:{destroy:()=>void}|undefined;
    const loading=import('./AdminLogin').then(m=>{if(active)ui=m.mountLogin(host,async()=>{location.replace('./admin.html');});});
    loading.catch(()=>{host.textContent=tr('登录界面未能载入，请刷新重试');});
    return {destroy:()=>{active=false;ui?.destroy();}};
  }
  onMount(()=>{
    const refresh=async()=>{session=await currentSession();ready=true;};
    void refresh();
    function changed(e:StorageEvent){if(e.key===receiptKey && JSON.parse(e.newValue || '{}').subject!==session.subject)location.reload();}
    window.addEventListener('online',refresh);window.addEventListener('storage',changed);
    return ()=>{window.removeEventListener('online',refresh);window.removeEventListener('storage',changed);};
  });
</script>
{#if home}
  <Home error={errors[result || ''] || ''} signedIn={!!session.role}/>
{:else if session.role && (!admin || session.subject==='admin')}
  {#await import('./Workspace.svelte') then module}
    {#key session.subject}
      <module.default role={session.role} logout={signOut} driveGranted={!!session.drive} notesConnected={!!session.notability} authResult={result || ''}/>
    {/key}
  {:catch}
    <main class="login-screen"><button type="button" onclick={()=>location.reload()}>{tr('无法打开画板，点此重试')}</button></main>
  {/await}
{:else if admin}
  <main class="login-screen" aria-label={tr('画布登录')}>{#if ready}<div class="login-panel" use:mountLogin></div>{/if}</main>
{:else if ready}
  <Home error={errors[result || ''] || ''} signedIn={false}/>
{/if}
