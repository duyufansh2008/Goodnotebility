import {startDiagnostics} from './render/diagnostics';
import { mount } from 'svelte';
import Entrance from './Entrance.svelte';
import App from './App.svelte';
import {initializeWorkerLanguage,language,tr} from './i18n';
import {requestLanguage} from './language';
import {policyAt} from './policies';
import {privacyBoardPath} from './privacy-copy';
import {homeCopy} from './home';
import {appName,isHome} from './routes';
import './appearance.css';
import './plain-controls.css';
import {plainControls} from './glass-effects';

document.documentElement.toggleAttribute('data-plain-controls',plainControls);
startDiagnostics();
const target=document.getElementById('app')!;
const policy=policyAt(location.pathname);
const boardLanguage=location.pathname===privacyBoardPath && new URLSearchParams(location.search).get('lang');
if(boardLanguage)initializeWorkerLanguage(requestLanguage(boardLanguage,language));
document.documentElement.lang=language;
if(language!=='zh-Hans')document.querySelector('link[rel="manifest"]')?.setAttribute('href','/write/manifest.'+language+'.webmanifest');
if(policy){
  const {title}=policy.copy[language];
  document.title=title+' · Miles-write';
  document.querySelector('meta[name="description"]')?.setAttribute('content','Miles-write · '+title);
  target.replaceChildren();
  mount(App,{target,props:{policy}});
}else{
  document.title=isHome(location.pathname)?appName+' · '+homeCopy.productTitle:
    tr(location.pathname.endsWith('/changes.html')?'画布更新记录 · Miles':'手写画布 · Miles');
  document.querySelector('meta[name="description"]')?.setAttribute('content',homeCopy.intro);
  target.replaceChildren();
  mount(Entrance,{target});
}
if (!policy && import.meta.env.PROD && 'serviceWorker' in navigator) {
  const register=()=>{
    const worker=document.querySelector<HTMLMetaElement>('meta[name="write-worker"]');
    if(worker) navigator.serviceWorker.register(worker.content, { scope: './', updateViaCache: 'none' }).catch(() => {});
  };
  if(document.readyState==='complete')register();
  else window.addEventListener('load',register,{once:true});
}
