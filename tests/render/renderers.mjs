import assert from 'node:assert/strict';
import {chromium,webkit} from 'playwright';
import {enter,preview} from '../fixtures/accounts.mjs';

const server=await preview({preview:{host:'127.0.0.1',port:0}});
const baseline=process.env.WRITE_BASE_DIST && await preview({build:{outDir:process.env.WRITE_BASE_DIST},preview:{host:'127.0.0.1',port:0}});
const address=server=>'http://127.0.0.1:'+server.httpServer.address().port+'/write/';
// Enable a working Vulkan swap chain for Chromium's software WebGPU on headless Linux.
const safari=process.env.WRITE_BROWSER==='webkit';
const browser=safari ? await webkit.launch({executablePath:process.env.WRITE_WEBKIT}) : await chromium.launch({args:['--enable-unsafe-webgpu','--enable-unsafe-swiftshader',
  '--use-angle=swiftshader','--enable-features=Vulkan','--use-vulkan=swiftshader']});
const pictures={},reference={};
try{
  const modes=safari?['legacy',...(baseline?['baseline-legacy']:[])]:['legacy',...(baseline?['baseline-worker']:[]),'webgpu-worker','webgpu'];
  for(const mode of modes){
    const page=await browser.newPage({locale:'zh-CN',viewport:{width:720,height:520},reducedMotion:'reduce',serviceWorkers:'block'});
    const errors=[];
    page.on('pageerror',e=>errors.push(e.message));
    await page.addInitScript(mode=>{
      if(mode==='webgpu-worker'){
        const url=new URL(location.href);url.searchParams.set('render-metrics','');
        history.replaceState(null,'',url);
        window.paperMetrics=[];
        window.addEventListener('write-gpu-metrics',e=>{if(e.detail.layer==='paper')window.paperMetrics.push(e.detail);});
      }
      if(mode==='legacy' || mode==='baseline-legacy'){Object.defineProperty(navigator,'gpu',{value:undefined});return;}
      const WorkerClass=window.Worker;
      window.Worker=class extends WorkerClass{
        constructor(url,options){
          if(options?.name==='write-paper' && mode==='webgpu')throw Error('worker unavailable');
          super(url,options);
          const lose=()=>this.dispatchEvent(new ErrorEvent('error',{cancelable:true}));
          if(options?.name==='write-paper')window.losePaper=lose;
          if(options?.name==='miles-glass')window.loseGlass=lose;
        }
      };
      if(mode==='webgpu'){
        const create=GPUDevice.prototype.createTexture,destroy=GPUTexture.prototype.destroy;
        const owners=new WeakMap();
        window.paperTextureBalance={created:0,released:0,live:0};
        GPUDevice.prototype.createTexture=function(...args){
          const texture=create.apply(this,args);
          if(texture.format==='r8unorm'){
            owners.set(texture,texture.width*texture.height);
            window.paperTextureBalance.created++;
            window.paperTextureBalance.live+=texture.width*texture.height;
          }
          return texture;
        };
        GPUTexture.prototype.destroy=function(...args){
          const bytes=owners.get(this);
          if(bytes){
            owners.delete(this);
            window.paperTextureBalance.live-=bytes;
            window.paperTextureBalance.released++;
          }
          return destroy.apply(this,args);
        };
      }
      const request=GPUAdapter.prototype.requestDevice;
      GPUAdapter.prototype.requestDevice=async function(...args){
        const device=await request.apply(this,args);
        (window.writeDevices??=[]).push(device);
        device.addEventListener('uncapturederror',e=>(window.writeErrors??=[]).push(e.error.message));
        return device;
      };
    },mode);
    const original=mode.startsWith('baseline-');
    if(!safari)await page.route('**/paper.worker-*.js',async route=>{
      const response=await route.fetch();
      await route.fulfill({response,body:`
        const requestDevice=GPUAdapter.prototype.requestDevice;
        GPUAdapter.prototype.requestDevice=async function(...args){
          const device=await requestDevice.apply(this,args);
          self.paperDevice=device;
          self.validationErrors=[];
          device.addEventListener('uncapturederror',e=>self.validationErrors.push(e.error.message));
          return device;
        };
      `+await response.text()});
    });
    await enter(page,address(original?baseline:server));
    const paper=page.locator('.paper.ready');
    await paper.waitFor();
    if(original)await page.locator('.tools[data-glass-ready]').waitFor();
    else await page.waitForFunction(mode=>document.querySelector('.paper')?.dataset.renderer===(mode==='legacy'?'canvas2d':mode)
      && document.documentElement.dataset.glassRenderer===(mode==='legacy'?'webgl2':'webgpu'),mode);
    const capture=async(name,selector)=>{
      const pixels=await page.locator(selector).first().evaluate((c,isPaper)=>{
        const ctx=isPaper?window.paperPixels(c):c.getContext('2d');
        const image=isPaper?ctx.getImageData(90,150,380,240):ctx.getImageData(0,0,c.width,c.height);
        const {data}=image;
        // Compare premultiplied channels, including alpha at transparent edges.
        for(let i=0;i<data.length;i+=4)for(let n=i;n<i+3;n++)data[n]=data[n]*data[i+3]/255;
        const chunks=[];for(let i=0;i<data.length;i+=8192)chunks.push(String.fromCharCode(...data.subarray(i,i+8192)));
        return btoa(chunks.join(''));
      },selector==='.paper');
      const bytes=Buffer.from(pixels,'base64');
      assert(bytes.some((v,i)=>i%4===3 && v>90),name+' is visible');
      if(mode==='legacy'){pictures[name]=bytes;return;}
      const compare=(prior,label)=>{
        assert.equal(bytes.length,prior.length);
        let total=0,over=0;
        for(let i=0;i<bytes.length;i++){const delta=Math.abs(bytes[i]-prior[i]);total+=delta;if(delta>12)over++;}
        console.log(name,label,'mean channel difference',(total/bytes.length).toFixed(3),'fraction over 12',(over/bytes.length).toFixed(4));
        assert(total/bytes.length<2 && over/bytes.length<.025,name+' drifted');
      };
      compare(pictures[name],'Canvas2D/WebGL2');
      if(original)reference[name]=bytes;
      else if(reference[name])compare(reference[name],'previous WebGPU');
    };
    const button=name=>page.getByRole('button',{name,exact:true});
    const still=()=>page.evaluate(()=>window.paperSettled());
    const pen=async(type,x,y)=>paper.evaluate((c,[type,x,y])=>{
      c.setPointerCapture=()=>{};
      c.dispatchEvent(new PointerEvent(type,{bubbles:true,pointerType:'pen',pointerId:301,
        button:0,buttons:type==='pointerup'?0:1,clientX:x,clientY:y,pressure:.65,altitudeAngle:.65,azimuthAngle:.4,twist:22}));
    },[type,x,y]);
    const line=async(y,dy=0)=>{await pen('pointerdown',92,y);await pen('pointermove',250,y+dy);await pen('pointerup',250,y+dy);await still();};
    if(mode==='webgpu-worker'){
      const worker=page.workers().find(w=>w.url().includes('paper.worker'));
      await worker.evaluate(()=>{
        self.writingFrames=0;
        self.addEventListener('message',({data})=>{if(data.frame?.stroke)self.writingFrames++;});
      });
      await pen('pointerdown',400,290);
      assert(await page.evaluate(()=>{
        const c=document.querySelector('.paper'),k=c.width/c.clientWidth;
        return c.hasAttribute('data-pencil-preview') && c.getContext('2d').getImageData(400*k,290*k,1,1).data[3]>30;
      }),'the contact event draws the first dot before a worker reply');
      await pen('pointermove',404,290);await still();
      const tip=await page.locator('.pencil-tip').evaluate(c=>({w:c.width,h:c.height,visible:!c.hidden}));
      assert(tip.visible && tip.w*tip.h<1080*780*.02,'the revisable tip occupies a small surface');
      assert.equal(await worker.evaluate(()=>self.writingFrames),0,'ordinary pencil samples need no worker frames');
      console.log('first contact visible on input canvas; tip backing',tip,'worker stroke frames 0');
      await pen('pointerup',404,290);await still();await button('撤销').click();await still();
    }
    // A bent trace stays freehand even if the software renderer takes longer than the shape-hold timer.
    await pen('pointerdown',92,140);await pen('pointermove',162,184);await pen('pointermove',250,146);await still();
    await capture('active pencil','.paper');await pen('pointerup',250,146);await still();
    await button('荧光笔').click();await line(138,20);
    await pen('pointerdown',205,136);await pen('pointermove',172,194);await pen('pointermove',130,155);await still();
    await capture('active marker','.paper');await pen('pointerup',130,155);await still();
    await button('橡皮').click();await line(155,-25);
    await capture('committed ink and eraser','.paper');await button('撤销').click();await still();
    await capture('undo','.paper');
    await button('铅笔').click();await page.locator('.glass-slider.ready').first().waitFor();
    if(!original)await page.waitForFunction(mode=>document.documentElement.dataset.sliderRenderer===(mode==='legacy'?'webgl2':'webgpu'),mode);
    await page.mouse.move(45,460);await page.waitForTimeout(550);await still();
    await capture('slider','.glass-slider.ready canvas');
    await capture('toolbar','[data-glass-ready] > canvas.glass-surface');
    if(mode==='webgpu-worker' || mode==='webgpu'){
      assert.equal(await page.evaluate(()=>[...window.writeDevices].filter(device=>device instanceof GPUDevice).length),1,
        'the window shares one GPU device for its rendered surfaces and controls');
    }
    if(mode==='webgpu-worker'){
      const worker=page.workers().find(w=>w.url().includes('paper.worker'));
      const limits=await worker.evaluate(()=>{
        const done=GPUQueue.prototype.onSubmittedWorkDone;
        const submit=GPUQueue.prototype.submit;
        self.queue={pending:0,peak:0,frames:0,submits:0};
        self.addEventListener('message',({data})=>{if(data.frame)self.queue.frames++;});
        GPUQueue.prototype.submit=function(...args){
          self.queue.submits++;
          self.queue.peak=Math.max(self.queue.peak,++self.queue.pending);
          return submit.apply(this,args);
        };
        GPUQueue.prototype.onSubmittedWorkDone=async function(...args){
          await done.apply(this,args);
          await new Promise(resolve=>setTimeout(resolve,100));
          self.queue.pending--;
        };
        return {timestamps:self.paperDevice.features.has('timestamp-query')};
      });
      await button('荧光笔').click();
      const initial=await worker.evaluate(()=>self.queue.frames);
      await page.waitForTimeout(700);
      assert.equal(await worker.evaluate(()=>self.queue.frames),initial,'resting paper never polls or submits');
      await paper.evaluate(async c=>{
        const sample=(type,i,dt=0)=>{
          const e=new PointerEvent(type,{bubbles:true,pointerId:441,pointerType:'pen',button:0,
            buttons:type==='pointerup'?0:1,pressure:.7,clientX:390+i*.9,clientY:258+Math.sin(i/9)*9});
          Object.defineProperty(e,'timeStamp',{value:performance.now()+dt});
          return e;
        };
        c.dispatchEvent(sample('pointerdown',0));
        await new Promise(resolve=>setTimeout(resolve,8));
        for(let i=1;i<=120;i+=3){
          const coalesced=[sample('pointermove',i,-2),sample('pointermove',i+1,-1)];
          const move=sample('pointermove',i+2);
          Object.defineProperty(move,'getCoalescedEvents',{value:()=>coalesced});
          c.dispatchEvent(move);
          await new Promise(resolve=>setTimeout(resolve,8));
        }
        c.dispatchEvent(sample('pointerup',121));
      });
      await still();
      await page.waitForFunction(()=>document.querySelector('.saved')?.textContent==='已存本机');
      const points=await page.evaluate(async()=>{
        const db=await new Promise(resolve=>{const r=indexedDB.open(window.personalDatabase());r.onsuccess=()=>resolve(r.result);});
        try{
          const rows=await new Promise(resolve=>{
            const r=db.transaction('strokes').objectStore('strokes').getAll();r.onsuccess=()=>resolve(r.result);
          });
          return rows.filter(row=>row.tool==='marker').sort((a,b)=>a.id.localeCompare(b.id)).at(-1)?.points.length;
        }finally{db.close();}
      });
      assert.equal(points,122,'persist every real and coalesced sample under GPU pressure');
      const queue=await worker.evaluate(()=>self.queue);
      assert(queue.submits>=3 && queue.peak===2 && queue.submits<40,'a slow GPU keeps two in flight and coalesces display frames');
      assert.deepEqual(await worker.evaluate(()=>self.validationErrors),[],'paper device reports no validation errors');
      const metrics=await page.evaluate(()=>window.paperMetrics);
      assert(metrics.some(m=>m.resident>0 && m.queueMs>=0 && m.submitMs>=0),'report resource and submission telemetry');
      if(limits.timestamps)assert(metrics.some(m=>m.gpuMs>0),'supported targets report an actual GPU timestamp sample');
      console.log('GPU pressure',queue,'samples',points,'timestamp feature',limits.timestamps);
      await button('铅笔').click();
    }
    if(mode==='webgpu'){
      await button('荧光笔').click();
      for(let i=0;i<12;i++){
        const width=i%2?720:760;
        await page.setViewportSize({width,height:520});
        await page.waitForFunction(w=>document.querySelector('.paper').width===w*1.5,width);
        await pen('pointerdown',360,400);await pen('pointermove',415,400);await still();
        await pen('pointerup',420,400);await still();
      }
      const result=await paper.evaluate(c=>({...window.paperTextureBalance,maxBytes:c.width*c.height*2}));
      assert(result.created>=24 && result.released===result.created-2 && result.live===result.maxBytes,
        'repeated resize releases old full-precision masks and keeps only the two active ones');
      console.log('12 resize cycles',result);
      await button('铅笔').click();
    }
    if(mode!=='legacy' && !original){
      assert.deepEqual(await page.evaluate(()=>window.writeErrors||[]),[]);
      await pen('pointerdown',100,205);await pen('pointermove',170,205);await still();
      if(mode==='webgpu-worker'){
        const worker=page.workers().find(w=>w.url().includes('paper.worker'));
        await worker.evaluate(()=>self.paperDevice.destroy());
      }
      await page.evaluate(()=>{for(const device of window.writeDevices)device.destroy();});
      await page.waitForFunction(()=>document.querySelector('.paper').dataset.renderer==='canvas2d'
        && document.documentElement.dataset.glassRenderer==='webgl2' && document.documentElement.dataset.sliderRenderer==='webgl2');
      await pen('pointerup',240,205);await still();
      const intact=()=>page.waitForFunction(()=>{const c=document.querySelector('.paper'),r=c.width/c.clientWidth;return window.paperPixels(c).getImageData(200*r,205*r,1,1).data[3]>0;});
      await intact();
      try{await page.waitForFunction(mode=>document.querySelector('.paper').dataset.renderer===mode,mode,{timeout:10000});}
      catch(error){
        console.error('GPU recovery state',mode,await paper.getAttribute('data-renderer'),page.workers().map(w=>w.url()));
        throw error;
      }
      await still();await intact();
      await page.waitForFunction(()=>document.documentElement.dataset.glassRenderer==='webgpu'
        && document.documentElement.dataset.sliderRenderer==='webgpu');
    }
    assert.deepEqual(errors,[]);await page.close();
  }
}finally{await browser.close();await server.close();if(baseline)await baseline.close();}
