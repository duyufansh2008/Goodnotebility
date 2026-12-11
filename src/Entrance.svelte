<script lang="ts">
  import {tr} from './i18n';
  import { onMount, tick } from 'svelte';
  import { currentRole, signOut, type Role } from './access';
  import Workspace from './Workspace.svelte';
  import './write.css';
  let ready=$state(false),role=$state<Role|null>(null);
  function mountLogin(host:HTMLElement){
    let active=true,ui:{destroy:()=>void}|undefined;
    void import('./Login').then(m=>{
      if(active)ui=m.mountLogin(host,r=>{role=r;return tick();});
    }).catch(()=>{host.textContent=tr("登录界面未能载入，请刷新重试");});
    return {destroy:()=>{active=false;ui?.destroy();}};
  }
  async function logout(){await signOut();role=null;}
  onMount(()=>{
    void currentRole().then(r=>{role=r;ready=true;});
    const online=()=>{if(role==='offline')void currentRole().then(r=>role=r);};
    window.addEventListener('online',online);return ()=>window.removeEventListener('online',online);
  });
</script>
{#if role}<Workspace {role} {logout}/>
{:else}<main class="login-screen" aria-label={tr("画布登录")}>{#if ready}<div class="login-panel" use:mountLogin></div>{/if}</main>{/if}
