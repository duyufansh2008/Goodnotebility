import { mount } from 'svelte';
import App from './Workspace.svelte';
mount(App, { target: document.getElementById('app')! });
if (import.meta.env.PROD && 'serviceWorker' in navigator) {
  window.addEventListener('load', () => {
    const worker=document.querySelector<HTMLMetaElement>('meta[name="write-worker"]');
    if(worker) navigator.serviceWorker.register(worker.content, { scope: './', updateViaCache: 'none' }).catch(() => {});
  });
}
