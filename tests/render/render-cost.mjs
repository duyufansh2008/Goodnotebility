// WRITE_BASE_DIST points at a previous /write release for the same synthetic workload.
import assert from 'node:assert/strict';
import {chromium} from 'playwright';
import {enter,preview} from '../fixtures/accounts.mjs';

const server=await preview({build:{outDir:process.env.WRITE_BASE_DIST || 'dist'},preview:{host:'127.0.0.1',port:0}});
const browser=await chromium.launch({args:['--enable-unsafe-webgpu','--enable-unsafe-swiftshader',
  '--use-angle=swiftshader','--enable-features=Vulkan','--use-vulkan=swiftshader']});
try{
  const page=await browser.newPage({locale:'zh-CN',viewport:{width:900,height:660},reducedMotion:'reduce',serviceWorkers:'block'});
  await page.addInitScript(()=>{
    const counts=window.renderCost={copies:0,ms:0,windowSubmits:0,externalImageBytes:0};
    const submit=GPUQueue.prototype.submit;
    GPUQueue.prototype.submit=function(...args){counts.windowSubmits++;return submit.apply(this,args);};
    const transfer=GPUQueue.prototype.copyExternalImageToTexture;
    GPUQueue.prototype.copyExternalImageToTexture=function(src,dst,size){
      counts.externalImageBytes+=(size.width ?? size[0])*(size.height ?? size[1])*4;
      return transfer.call(this,src,dst,size);
    };
    const raf=requestAnimationFrame.bind(window);
    window.requestAnimationFrame=fn=>raf(t=>{const start=performance.now();try{fn(t);}finally{counts.ms+=performance.now()-start;}});
    const draw=CanvasRenderingContext2D.prototype.drawImage;
    CanvasRenderingContext2D.prototype.drawImage=function(...args){counts.copies++;return draw.apply(this,args);};
  });
  await page.route('**/paper.worker-*.js',async route=>{
    const response=await route.fetch();
    await route.fulfill({response,body:`
      self.gpuCost={submits:0,textureStorage:0,maxAttachment:0,uploadBytes:0};
      const submit=GPUQueue.prototype.submit;
      GPUQueue.prototype.submit=function(...args){self.gpuCost.submits++;return submit.apply(this,args);};
      const createTexture=GPUDevice.prototype.createTexture;
      GPUDevice.prototype.createTexture=function(desc){
        const texture=createTexture.call(this,desc);
        if(desc.usage & GPUTextureUsage.RENDER_ATTACHMENT){
          const bytes=texture.width*texture.height*(texture.format==='r8unorm'?1:4);
          self.gpuCost.textureStorage+=bytes;
          if(texture.format!=='r8unorm')self.gpuCost.maxAttachment=Math.max(self.gpuCost.maxAttachment,bytes);
        }
        return texture;
      };
      const copy=GPUQueue.prototype.copyExternalImageToTexture;
      GPUQueue.prototype.copyExternalImageToTexture=function(src,dst,size){
        self.gpuCost.uploadBytes+=(size.width ?? size[0])*(size.height ?? size[1])*4;
        return copy.call(this,src,dst,size);
      };
    `+await response.text()});
  });
  await enter(page,'http://127.0.0.1:'+server.httpServer.address().port+'/write/');
  await page.locator('.paper.ready').waitFor();
  const strokes=Array.from({length:300},(_,i)=>({id:'bench-'+String(i).padStart(4,'0'),tool:i%4?'pencil':'marker',
    size:i%4?3:15,angle:0,points:Array.from({length:24},(_,j)=>({x:30+i%20*40+j*1.5,
      y:40+Math.floor(i/20)*34+Math.sin(j*.3+i)*7,t:j*5,p:.6,alt:1,az:.5,roll:0}))}));
  strokes.push({id:'probe',tool:'marker',size:12,angle:0,points:[48,95].map((y,t)=>({x:75,y:y+510,t,p:.8,alt:1.57,az:0,roll:0}))});
  const view={camera:{x:0,y:0,zoom:1},tool:'pencil',angle:35,selectedPdf:'',
    colors:{pencil:'#282828',marker:'#f1d53c',text:'#282828'},sizes:{pencil:7,eraser:26,marker:15,text:20}};
  await page.locator('input[aria-label="导入本机文件"]').setInputFiles({name:'scene.json',mimeType:'application/json',
    buffer:Buffer.from(JSON.stringify({format:'miles-write',version:3,strokes,view}))});
  await page.getByRole('status').filter({hasText:'已恢复画板 · 301 个对象'}).waitFor();
  await page.waitForFunction(()=>document.querySelector('.paper').dataset.renderer==='webgpu-worker');
  await page.waitForTimeout(1500);
  const worker=page.workers().find(w=>w.url().includes('paper.worker'));
  const beforeIdle=await worker.evaluate(()=>self.gpuCost.submits);
  await page.waitForTimeout(650);
  assert.equal(await worker.evaluate(()=>self.gpuCost.submits),beforeIdle,'reading at rest does not submit paper work');
  const idleWindows=await page.evaluate(()=>window.renderCost.windowSubmits);
  await page.waitForTimeout(650);
  assert.equal(await page.evaluate(()=>window.renderCost.windowSubmits),idleWindows,'reading at rest does not submit window GPU work');
  for(const mode of ['pan','write']){
    const result=await page.evaluate(async mode=>{
      const c=document.querySelector('.paper'),m=window.renderCost;
      c.setPointerCapture=()=>{};
      const pen=(type,i)=>c.dispatchEvent(new PointerEvent(type,{bubbles:true,pointerType:'pen',pointerId:301,
        buttons:type==='pointerup'?0:1,button:0,pressure:.7,altitudeAngle:.7,clientX:100+i*5,clientY:585+Math.sin(i*.2)*8}));
      const frame=()=>new Promise(resolve=>requestAnimationFrame(resolve));
      const probe=document.createElement('canvas');probe.width=probe.height=1;
      const sample=probe.getContext('2d',{willReadFrequently:true});
      const visible=(x,y)=>{
        const source=document.querySelector('main[data-navigating]')?window.navigationTile(x,y):
          (c.dataset.renderer?.startsWith('webgpu')?document.querySelector('.gpu-paper'):c);
        sample.clearRect(0,0,1,1);
        const read=layer=>{
          const rect=layer.getBoundingClientRect();
          sample.drawImage(layer,Math.floor((x-rect.x)*layer.width/rect.width),Math.floor((y-rect.y)*layer.height/rect.height),1,1,0,0,1,1);probes++;
        };
        if(c.hasAttribute('data-pencil-preview')){
          const tip=document.querySelector('.pencil-tip');
          if(tip && !tip.hidden){
            const r=tip.getBoundingClientRect();
            if(x>=r.x && x<r.right && y>=r.y && y<r.bottom){
              read(tip);
              if(sample.getImageData(0,0,1,1).data[3]>30)return true;
            }
          }
          read(c);
          if(sample.getImageData(0,0,1,1).data[3]>30)return true;
        }
        if(!source)return false;
        read(source);
        return sample.getImageData(0,0,1,1).data[3]>30;
      };
      // Both backends must present the same new pixel. Count the probe blits separately.
      let probes=0,probeMs=0;
      const next=async(x,y)=>{const start=performance.now();do{await frame();const testing=performance.now();const found=visible(x,y);probeMs+=performance.now()-testing;if(found)return;}while(performance.now()-start<5000);throw Error('Expected '+mode+' ink at '+x+','+y+' / '+JSON.stringify({renderer:c.dataset.renderer,nav:!!document.querySelector('main[data-navigating]'),rect:c.getBoundingClientRect().toJSON(),tile:window.navigationTile(x,y)?.getBoundingClientRect().toJSON()}));};
      if(mode==='write'){pen('pointerdown',0);await next(100,585);}
      probes=probeMs=0;
      const before={...m},times=[];
      let dispatchMs=0;
      for(let i=1;i<=64;i++){
        const start=performance.now();
        if(mode==='pan')c.dispatchEvent(new WheelEvent('wheel',{bubbles:true,deltaX:i%2?8:-8,cancelable:true}));
        else pen('pointermove',i);
        dispatchMs+=performance.now()-start;
        if(mode==='pan')await next(i%2?67:75,565);
        else await next(100+i*5,585+Math.sin(i*.2)*8);
        times.push(performance.now()-start);
      }
      const result={renderer:c.dataset.renderer||'canvas2d',updates:times.length,
        inputAndRafMs:+(m.ms-before.ms+dispatchMs).toFixed(1),canvasCopies:m.copies-before.copies-probes,
        windowQueueSubmits:m.windowSubmits-before.windowSubmits,windowExternalImageBytes:m.externalImageBytes-before.externalImageBytes,
        glass:{surfaces:document.documentElement.dataset.glassRenderer,atlas:document.querySelector('.live-lenses')?.dataset.renderer??null}};
      const worstUpdate=1+times.indexOf(Math.max(...times));
      const firstMs=+times[0].toFixed(1);
      times.sort((a,b)=>a-b);
      if(mode==='write')pen('pointerup',64);
      return {...result,firstMs,worstUpdate,probeMs:+probeMs.toFixed(1),p50Ms:+times[31].toFixed(1),p95Ms:+times[60].toFixed(1),p99Ms:+times[63].toFixed(1)};
    },mode);
    assert.equal(result.updates,64);console.log(mode,JSON.stringify(result));await page.waitForTimeout(600);
  }
  // Measure texture traffic separately from the synchronous pixel probes above.
  await page.getByRole('button',{name:'荧光笔',exact:true}).click();
  await page.locator('.paper').evaluate(async c=>{
    const pen=(type,i)=>c.dispatchEvent(new PointerEvent(type,{bubbles:true,pointerType:'pen',
      pointerId:303,button:0,buttons:type==='pointerup'?0:1,pressure:.64,clientX:120+i*4,clientY:520+Math.sin(i/7)*14}));
    pen('pointerdown',0);
    for(let i=1;i<=64;i++){
      await new Promise(requestAnimationFrame);
      pen('pointermove',i);
    }
    await new Promise(requestAnimationFrame);
    pen('pointerup',65);
  });
  await page.evaluate(()=>window.paperSettled());
  const resources=await worker.evaluate(()=>self.gpuCost);
  assert(resources.submits>0 && resources.maxAttachment>0,'measure the paper WebGPU renderer');
  console.log('marker',JSON.stringify(resources));
}finally{await browser.close();await server.close();}
