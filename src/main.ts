import { mount } from 'svelte';
import Entrance from './Entrance.svelte';
import App from './App.svelte';
import {language,tr} from './i18n';
import {policyAt} from './policies';
import {homeCopy} from './home';
const target=document.getElementById('app')!;
const policy=policyAt(location.pathname);
document.documentElement.lang=language;
if(language!=='zh-Hans')document.querySelector('link[rel="manifest"]')?.setAttribute('href','/write/manifest.'+language+'.webmanifest');
if(policy){
  const {title}=policy.copy[language];
  document.title=title+' · Miles Write';
  document.querySelector('meta[name="description"]')?.setAttribute('content','Miles Write · '+title);
  target.replaceChildren();
  mount(App,{target,props:{policy}});
}else{
  document.title=tr(location.pathname.endsWith('/changes.html')?'画布更新记录 · Miles':'手写画布 · Miles');
  document.querySelector('meta[name="description"]')?.setAttribute('content',homeCopy.intro);
  mount(Entrance,{target});
}
if (!policy && import.meta.env.PROD && 'serviceWorker' in navigator) {
  window.addEventListener('load', () => {
    const worker=document.querySelector<HTMLMetaElement>('meta[name="write-worker"]');
    if(worker) navigator.serviceWorker.register(worker.content, { scope: './', updateViaCache: 'none' }).catch(() => {});
  });
}
