import assert from 'node:assert/strict';
import {chromium} from 'playwright';
import {enter,preview} from './invites.mjs';

const server=await preview({preview:{host:'127.0.0.1',port:0}});
const baseline=process.env.WRITE_BASE_DIST && await preview({build:{outDir:process.env.WRITE_BASE_DIST},preview:{host:'127.0.0.1',port:0}});
const address=server=>'http://127.0.0.1:'+server.httpServer.address().port+'/write/';
// Enable a working Vulkan swap chain for Chromium's software WebGPU on headless Linux.
const browser=await chromium.launch({args:['--enable-unsafe-webgpu','--enable-unsafe-swiftshader',
  '--use-angle=swiftshader','--enable-features=Vulkan','--use-vulkan=swiftshader']});
const pictures={};
try{
  for(const mode of ['legacy','webgpu-worker','webgpu']){
    const page=await browser.newPage({viewport:{width:720,height:520},reducedMotion:'reduce'});
    const errors=[];
    page.on('pageerror',e=>errors.push(e.message));
    await page.addInitScript(mode=>{
      if(mode==='legacy'){Object.defineProperty(navigator,'gpu',{value:undefined});return;}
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
      const request=GPUAdapter.prototype.requestDevice;
      GPUAdapter.prototype.requestDevice=async function(...args){
        const device=await request.apply(this,args);
        (window.writeDevices??=[]).push(device);
        device.addEventListener('uncapturederror',e=>(window.writeErrors??=[]).push(e.error.message));
        return device;
      };
    },mode);
    const original=baseline && mode==='legacy';
    await enter(page,address(original?baseline:server));
    const paper=page.locator('.paper.ready');
    await paper.waitFor();
    if(original)await page.locator('.tools[data-glass-ready]').waitFor();
    else await page.waitForFunction(mode=>document.querySelector('.paper')?.dataset.renderer===(mode==='legacy'?'canvas2d':mode)
      && document.documentElement.dataset.glassRenderer===(mode==='legacy'?'webgl2':'webgpu-worker'),mode);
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
      const prior=pictures[name];assert.equal(bytes.length,prior.length);
      let total=0,over=0;
      for(let i=0;i<bytes.length;i++){const delta=Math.abs(bytes[i]-prior[i]);total+=delta;if(delta>12)over++;}
      console.log(name,'mean channel difference', (total/bytes.length).toFixed(3),'fraction over 12',(over/bytes.length).toFixed(4));
      assert(total/bytes.length<2 && over/bytes.length<.025,name+' drifted');
    };
    const button=name=>page.getByRole('button',{name,exact:true});
    const still=()=>page.evaluate(()=>window.paperSettled());
    const pen=async(type,x,y)=>paper.evaluate((c,[type,x,y])=>{
      c.setPointerCapture=()=>{};
      c.dispatchEvent(new PointerEvent(type,{bubbles:true,pointerType:'pen',pointerId:301,
        button:0,buttons:type==='pointerup'?0:1,clientX:x,clientY:y,pressure:.65,altitudeAngle:.65,azimuthAngle:.4,twist:22}));
    },[type,x,y]);
    const line=async(y,dy=0)=>{await pen('pointerdown',92,y);await pen('pointermove',250,y+dy);await pen('pointerup',250,y+dy);await still();};
    await pen('pointerdown',92,140);await pen('pointermove',250,146);await still();
    await capture('active graphite','.paper');await pen('pointerup',250,146);await still();
    await button('荧光笔').click();await line(138,20);
    await pen('pointerdown',205,136);await pen('pointermove',130,155);await still();
    await capture('active marker','.paper');await pen('pointerup',130,155);await still();
    await button('橡皮').click();await line(155,-25);
    await capture('committed ink and eraser','.paper');await button('撤销').click();await still();
    await capture('undo','.paper');
    await button('铅笔').click();await page.locator('.glass-slider.ready').first().waitFor();
    if(!original)await page.waitForFunction(mode=>document.documentElement.dataset.sliderRenderer===(mode==='legacy'?'webgl2':'webgpu'),mode);
    await page.mouse.move(45,460);await page.waitForTimeout(550);await still();
    await capture('slider','.glass-slider.ready canvas');
    await capture('toolbar','[data-glass-ready] > canvas.glass-surface');
    if(mode!=='legacy'){
      assert.deepEqual(await page.evaluate(()=>window.writeErrors||[]),[]);
      await pen('pointerdown',100,205);await pen('pointermove',170,205);await still();
      await page.evaluate(()=>{window.losePaper?.();window.loseGlass();for(const device of window.writeDevices)device.destroy();});
      await page.waitForFunction(()=>document.querySelector('.paper').dataset.renderer==='canvas2d'
        && document.documentElement.dataset.glassRenderer==='webgl2' && document.documentElement.dataset.sliderRenderer==='webgl2');
      await pen('pointerup',240,205);await still();
      await page.waitForFunction(()=>{const c=document.querySelector('.paper'),r=c.width/c.clientWidth;return window.paperPixels(c).getImageData(200*r,205*r,1,1).data[3]>0;});
    }
    assert.deepEqual(errors,[]);await page.close();
  }
}finally{await browser.close();await server.close();if(baseline)await baseline.close();}
