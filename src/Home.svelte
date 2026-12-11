<script lang="ts">
  import App from './App.svelte';
  import { language, tr } from './i18n';
  import { homeCopy as copy, homeSample } from './home';
  import { policies } from './policies';
  import { appName, homePath, workspacePath } from './routes';
  import './home.css';

  let { error, signedIn }: { error: string; signedIn: boolean } = $props();
  let practice=$state<HTMLElement>(null!);
  let highlighted=$state(false);
  function tryDemo(){
    practice.scrollIntoView({block:'nearest'});
    practice.focus({preventScroll:true});
    highlighted=true;
  }
  function login(host: HTMLElement){
    let active=true,ui:ReturnType<typeof import('./Login').mountLogin>|undefined;
    void import('./Login').then(module=>{
      if(active)ui=module.mountLogin(host,error,tryDemo);
    }).catch(()=>{
      if(active)host.textContent=tr('登录界面未能载入，请刷新重试');
    });
    return {destroy(){active=false;ui?.destroy();}};
  }
  function reveal(node: HTMLElement){
    if(matchMedia('(prefers-reduced-motion: reduce)').matches)return;
    node.dataset.reveal='waiting';
    const observer=new IntersectionObserver(entries=>{
      if(!entries.some(entry=>entry.isIntersecting))return;
      node.dataset.reveal='visible';
      observer.disconnect();
    },{rootMargin:'0px 0px -36px',threshold:.18});
    observer.observe(node);
    return {destroy:()=>observer.disconnect()};
  }
</script>

<main class="write-home" aria-label={appName}>
  <div class="home-aurora" aria-hidden="true"></div>
  <header class="home-masthead">
    <a class="home-brand" href={homePath} lang="en"><img src="/write/nib.svg" alt="" width="30" height="30">{appName}</a>
    <nav>
      <a href="#features">{copy.features}</a>
      <a href="#sign-in">{copy.signIn}</a>
    </nav>
  </header>
  <div class="home-content">
    <section class="home-hero">
      <div class="home-intro">
        <h1 lang="en">{appName}</h1>
        <p class="home-tagline">{copy.headline}</p>
        <p class="home-lede">{copy.intro}</p>
        <section class="home-login" id="sign-in" aria-labelledby="home-login-title">
          <h2 id="home-login-title">{tr('打开你的画板')}</h2>
          {#if signedIn}
            <a class="home-open" href={workspacePath}>{copy.openWorkspace}</a>
          {:else}
            <div use:login></div>
          {/if}
          <p>{copy.account}</p>
          <nav class="policy-links">
            {#each policies as policy}
              <a href={policy.path}>{policy.copy[language].title}</a>
            {/each}
          </nav>
        </section>
      </div>
      <section id="try-write" class="home-practice" tabindex="-1" bind:this={practice} class:highlighted aria-labelledby="home-practice-title">
        <header class="home-practice-cap">
          <h2 id="home-practice-title">{copy.demo}</h2>
          <span aria-hidden="true"></span>
        </header>
        <div class="home-demo">
          <App demo={{title:copy.demo,items:homeSample}}/>
          <div class="home-paper-reveal" aria-hidden="true"></div>
        </div>
        <p class="home-demo-hint">{copy.hint}</p>
      </section>
    </section>
    <section class="home-features" id="features" aria-labelledby="home-features-title">
      <h2 id="home-features-title">{copy.featureTitle}</h2>
      <div class="home-feature-list">
        {#each copy.cards as [title,description], index}
          <article use:reveal style:--index={index}>
            <div class="home-feature-art" aria-hidden="true">
              {#if index===0}
                <div class="home-strokes"><i></i><i></i><i></i></div>
              {:else if index===1}
                <div class="home-document"><i></i><i></i><i></i><i></i></div>
              {:else}
                <div class="home-answer"><span>y = ax²</span><i></i></div>
              {/if}
            </div>
            <h3>{title}</h3>
            <p>{description}</p>
          </article>
        {/each}
      </div>
    </section>
    <section class="home-usage" id="google-data">
      <h2>{copy.useTitle}</h2>
      <p>{copy.googleUse}</p>
      <h2 id="ai-use">{copy.tutorTitle}</h2>
      <p>{copy.tutorUse}</p>
    </section>
  </div>
</main>
