<script lang="ts">
  import { onMount } from 'svelte';
  import { currentRole, signOut, type Role } from './access';
  import Workspace from './Workspace.svelte';
  import './write.css';
  let ready=$state(false),role=$state<Role|null>(null);
  function mountInvite(host:HTMLElement){
    let active=true,ui:{destroy:()=>void}|undefined;
    void import('./Invite').then(m=>{if(active)ui=m.inviteForm(host,r=>role=r);}).catch(()=>{host.textContent='登录界面未能载入，请刷新重试';});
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
{:else}<main class="invite-screen" aria-label="画布登录">{#if ready}<div use:mountInvite></div>{/if}</main>{/if}
