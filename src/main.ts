import { mount } from 'svelte';
import App from './Entrance.svelte';
import {language,tr} from './i18n';
document.documentElement.lang=language;
if(language!=='zh-Hans')document.querySelector('link[rel="manifest"]')?.setAttribute('href','./manifest.'+language+'.webmanifest');
document.title=tr(location.pathname.endsWith('/changes.html')?'画布更新记录 · Miles':'手写画布 · Miles');
document.querySelector('meta[name="description"]')?.setAttribute('content',tr('为 Apple Pencil 设计的无限手写画布'));
mount(App, { target: document.getElementById('app')! });
if (import.meta.env.PROD && 'serviceWorker' in navigator) {
  window.addEventListener('load', () => {
    const worker=document.querySelector<HTMLMetaElement>('meta[name="write-worker"]');
    if(worker) navigator.serviceWorker.register(worker.content, { scope: './', updateViaCache: 'none' }).catch(() => {});
  });
}
