import assert from 'node:assert/strict';
import {chromium,webkit} from 'playwright';
import {enter,preview} from '../fixtures/accounts.mjs';

const baseline=process.env.WRITE_BASE_DIST;
const variant=process.env.WRITE_BASE_VARIANT || (baseline?'previous':'current');
const server=await preview({build:{outDir:baseline || 'dist'},preview:{host:'127.0.0.1',port:0}});
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/';
try {
  for(const name of (process.env.WRITE_ENGINES || 'chromium,webkit').split(',')){
    const browser=await ({chromium,webkit})[name].launch(name==='webkit'?{executablePath:process.env.WRITE_WEBKIT}:
      {args:['--enable-unsafe-webgpu','--enable-unsafe-swiftshader','--use-angle=swiftshader','--enable-features=Vulkan','--use-vulkan=swiftshader']});
    try{
      const page=await browser.newPage({locale:'zh-CN',viewport:{width:1024,height:768},hasTouch:true,deviceScaleFactor:2,
        userAgent:'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15) AppleWebKit/605.1.15 Version/26.0 Safari/605.1.15'});
      await page.addInitScript(()=>Object.defineProperty(navigator,'maxTouchPoints',{value:5}));
      const errors=[];
      page.on('pageerror',e=>errors.push(e.message));
      await enter(page,url);
      const report=await page.evaluate(async()=>{
        const canvas=document.querySelector('canvas.paper');
        const frame=()=>new Promise(requestAnimationFrame);
        canvas.setPointerCapture=()=>{};
        const event=(type,id,x,y,pen=false)=>canvas.dispatchEvent(new PointerEvent('pointer'+type,{
          bubbles:true,pointerType:pen?'pen':'touch',pointerId:id,clientX:x,clientY:y,button:0,
          buttons:type==='up'?0:1,pressure:type==='up'?0:.45+(x%13)*.02}));
        let tipPasses=0;
        const fill=CanvasRenderingContext2D.prototype.fill;
        CanvasRenderingContext2D.prototype.fill=function(...args){
          if(this.canvas.classList.contains('pencil-tip'))tipPasses++;
          return fill.apply(this,args);
        };
        const pen=(type,i)=>event(type,400,150+2*i,340+Math.sin(i*.17)*22,true);
        pen('down',0);
        const immediate=canvas.getContext('2d').getImageData(150*canvas.width/canvas.clientWidth,340*canvas.height/canvas.clientHeight,1,1).data[3]>30;
        const times=[];
        let last=await frame();
        for(let i=0;i<48;i++){
          for(let j=1;j<=6;j++)pen('move',i*6+j);
          const now=await frame();
          times.push(now-last);last=now;
        }
        // Lift before the last batch has a frame. The final three samples must survive.
        pen('move',289);pen('move',290);pen('up',291);
        CanvasRenderingContext2D.prototype.fill=fill;
        await window.paperSettled();
        const pixel=()=>{
          const k=canvas.width/canvas.clientWidth,y=340+Math.sin(291*.17)*22;
          return window.paperPixels(canvas).getImageData(Math.floor(732*k),Math.floor(y*k),1,1).data[3];
        };
        const endInk=pixel();
        const pinch=[];
        event('down',11,362,384);event('down',12,662,384);
        last=await frame();
        for(let n=1;n<=64;n++){
          const d=150*(1+.62*Math.sin(n*Math.PI/16));
          event('move',11,512-d,384);event('move',12,512+d,384);
          const now=await frame();pinch.push(now-last);last=now;
        }
        event('up',11,362,384);event('up',12,662,384);
        await window.paperSettled();
        const restored=pixel();
        const db=await new Promise(resolve=>{
          const req=indexedDB.open(window.personalDatabase());
          req.onsuccess=()=>resolve(req.result);
        });
        const rows=await new Promise(resolve=>{
          const req=db.transaction('strokes').objectStore('strokes').getAll();
          req.onsuccess=()=>resolve(req.result);
        });
        db.close();
        const summary=arr=>{
          arr.sort((a,b)=>a-b);
          return {median:Math.round(arr[Math.floor(.5*arr.length)]),p95:Math.round(arr[Math.floor(.95*arr.length)])};
        };
        return {variant:document.documentElement.dataset.renderVariant,renderer:canvas.dataset.renderer,immediate,
          tipPasses,samples:rows[0]?.points.length,positions:rows[0]?.points.every((p,i)=>p.x===150+i*2),
          endInk,restored,writing:summary(times),pinch:summary(pinch)};
      });
      console.log(name,JSON.stringify(report));
      assert.equal(report.variant,variant);
      assert.equal(report.samples,292);
      assert(report.positions && report.endInk>30 && report.restored>30);
      if(name==='chromium' || variant==='current')assert(report.immediate);
      if(name==='chromium'){
        if(variant==='current')assert(report.tipPasses>0 && report.tipPasses<=48,'one tip pass per burst');
      }
      assert.deepEqual(errors,[]);
    }finally{await browser.close();}
  }
}finally{await server.close();}
