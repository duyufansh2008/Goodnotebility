// WRITE_BASE_DIST points at a previous /write release for the same synthetic workload.
import assert from 'node:assert/strict';
import {chromium} from 'playwright';
import {enter,preview} from './invites.mjs';

const server=await preview({build:{outDir:process.env.WRITE_BASE_DIST || 'dist'},preview:{host:'127.0.0.1',port:0}});
const browser=await chromium.launch({args:['--enable-unsafe-webgpu','--enable-unsafe-swiftshader',
  '--use-angle=swiftshader','--enable-features=Vulkan','--use-vulkan=swiftshader']});
try{
  const page=await browser.newPage({viewport:{width:900,height:660},reducedMotion:'reduce'});
  await page.addInitScript(()=>{
    const counts=window.renderCost={paint:0,copies:0,ms:0};
    const raf=requestAnimationFrame.bind(window);
    window.requestAnimationFrame=fn=>raf(t=>{const start=performance.now();try{fn(t);}finally{counts.ms+=performance.now()-start;}});
    const clear=CanvasRenderingContext2D.prototype.clearRect,draw=CanvasRenderingContext2D.prototype.drawImage;
    CanvasRenderingContext2D.prototype.clearRect=function(...args){
      if(this.canvas.matches?.('.paper'))counts.paint++;return clear.apply(this,args);
    };
    CanvasRenderingContext2D.prototype.drawImage=function(...args){counts.copies++;return draw.apply(this,args);};
    const Original=window.Worker;
    window.Worker=class extends Original{
      constructor(url,options){super(url,options);if(options?.name==='write-paper')this.addEventListener('message',e=>{if(e.data==='drawn')counts.paint++;});}
    };
  });
  await enter(page,'http://127.0.0.1:'+server.httpServer.address().port+'/write/');
  await page.locator('.paper.ready').waitFor();
  const strokes=Array.from({length:300},(_,i)=>({id:'bench-'+String(i).padStart(4,'0'),tool:i%4?'pencil':'marker',
    size:i%4?3:15,angle:0,points:Array.from({length:24},(_,j)=>({x:30+i%20*40+j*1.5,
      y:40+Math.floor(i/20)*34+Math.sin(j*.3+i)*7,t:j*5,p:.6,alt:1,az:.5,roll:0}))}));
  await page.locator('input[aria-label="导入本机文件"]').setInputFiles({name:'scene.json',mimeType:'application/json',
    buffer:Buffer.from(JSON.stringify({format:'miles-write',version:3,strokes}))});
  await page.getByRole('status').filter({hasText:'已导入 300 个对象'}).waitFor();
  if(!process.env.WRITE_BASE_DIST)await page.waitForFunction(()=>document.querySelector('.paper').dataset.renderer==='webgpu-worker');
  await page.waitForTimeout(1500);
  for(const mode of ['pan','write']){
    const result=await page.evaluate(async mode=>{
      const c=document.querySelector('.paper'),m=window.renderCost;
      c.setPointerCapture=()=>{};
      const pen=(type,i)=>c.dispatchEvent(new PointerEvent(type,{bubbles:true,pointerType:'pen',pointerId:301,
        buttons:type==='pointerup'?0:1,button:0,pressure:.7,altitudeAngle:.7,clientX:100+i*5,clientY:310+Math.sin(i*.2)*18}));
      const frame=()=>new Promise(resolve=>requestAnimationFrame(resolve));
      // Compare equal numbers of painted input updates even when the worker coalesces events.
      const next=async count=>{const start=performance.now();do{await frame();if(performance.now()-start>5000)throw Error('Paper did not paint');}while(m.paint===count);};
      if(mode==='write'){const count=m.paint;pen('pointerdown',0);await next(count);}
      const startMs=m.ms,startCopies=m.copies,times=[];
      for(let i=1;i<=64;i++){
        const start=performance.now(),count=m.paint;
        if(mode==='pan')c.dispatchEvent(new WheelEvent('wheel',{deltaX:i%16<8?2:-2,cancelable:true}));
        else pen('pointermove',i);
        await next(count);times.push(performance.now()-start);
      }
      const result={renderer:c.dataset.renderer||'canvas2d',updates:times.length,
        mainRafMs:+(m.ms-startMs).toFixed(1),canvasCopies:m.copies-startCopies};
      times.sort((a,b)=>a-b);
      if(mode==='write')pen('pointerup',64);
      return {...result,p50Ms:+times[31].toFixed(1),p95Ms:+times[60].toFixed(1)};
    },mode);
    assert.equal(result.updates,64);console.log(mode,JSON.stringify(result));await page.waitForTimeout(600);
  }
}finally{await browser.close();await server.close();}
