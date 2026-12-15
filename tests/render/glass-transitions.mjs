import assert from 'node:assert/strict';
import {chromium} from 'playwright';
import {preview} from '../fixtures/accounts.mjs';

const baseline=process.env.WRITE_BASE_DIST;
const forceLegacy=process.env.WRITE_GLASS_FALLBACK==='1';
const forceGPU=process.env.WRITE_GLASS_BACKEND==='webgpu';
const server=await preview({build:{outDir:baseline||'dist'},preview:{host:'127.0.0.1',port:0}});
const browser=await chromium.launch({args:['--enable-unsafe-webgpu','--enable-unsafe-swiftshader',
  '--use-angle=swiftshader','--enable-features=Vulkan','--use-vulkan=swiftshader']});
try{
  const page=await browser.newPage({locale:'zh-CN',viewport:{width:820,height:680},serviceWorkers:'block'});
  await page.addInitScript(({forceLegacy,forceGPU})=>{
    if(forceGPU && window.GPUAdapterInfo)Object.defineProperty(GPUAdapterInfo.prototype,'isFallbackAdapter',{get:()=>false});
    if(forceLegacy)Object.defineProperty(navigator,'gpu',{value:undefined});
    else if(navigator.gpu){
      const original=GPUAdapter.prototype.requestDevice;
      GPUAdapter.prototype.requestDevice=async function(...args){
        const device=await original.apply(this,args);
        device.addEventListener('uncapturederror',e=>(window.gpuErrors??=[]).push(e.error.message));
        return device;
      };
    }
  },{forceLegacy,forceGPU});
  const errors=[];
  page.on('pageerror',e=>errors.push(e.message));
  await page.goto('http://127.0.0.1:'+server.httpServer.address().port+'/write/index.html');
  const button=page.getByRole('link',{name:'试写一笔'});
  await button.hover();
  // Allow an intended hover to warm the pipelines. Both builds use the same delay.
  await page.waitForTimeout(2000);
  const result=await button.evaluate(async link=>{
    const ticks=[];
    const renderers={},reasons={};
    const start=performance.now();
    link.click();
    let last=await new Promise(requestAnimationFrame);
    let first;
    for(let i=0;i<300;i++){
      for(const [name,selector] of [['gather','[data-glass-gather]'],['wave','[data-sweep-band]']]){
        const canvas=document.querySelector(selector);
        if(canvas){
          first??=performance.now()-start;
          renderers[name]=canvas.dataset.renderer||'webgl2';
          reasons[name]=canvas.dataset.rendererReason??null;
        }
      }
      const now=await new Promise(requestAnimationFrame);
      ticks.push(now-last);last=now;
      if(document.activeElement?.id==='try-write' && !document.querySelector('[data-sweep-band]'))break;
      if(performance.now()-start>25000)break;
    }
    ticks.sort((a,b)=>a-b);
    return {renderers,reasons,firstMs:Math.round(first??0),median:Math.round(ticks[Math.floor(ticks.length*.5)]),
      p95:Math.round(ticks[Math.floor(ticks.length*.95)]),complete:document.activeElement?.id==='try-write'};
  });
  assert(result.complete,'opening the demo still finishes after the transition');
  assert.deepEqual(await page.evaluate(()=>window.gpuErrors??[]),[]);
  assert.deepEqual(errors,[]);
  if(!baseline){
    assert.deepEqual(result.renderers,forceLegacy?{gather:'webgl2',wave:'webgl2'}:{gather:'webgpu',wave:forceGPU?'webgpu':'webgl2'});
    if(!forceLegacy && !forceGPU)assert.equal(result.reasons.wave,'swiftshader-profile');
  }
  console.log(JSON.stringify(result));
}finally{await browser.close();await server.close();}
