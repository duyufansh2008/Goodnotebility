import assert from 'node:assert/strict';
import {chromium,webkit} from 'playwright';
import {enter,preview} from './accounts.mjs';

const baseline=process.env.WRITE_BASE_DIST;
const server=await preview({build:{outDir:baseline || 'dist'},preview:{host:'127.0.0.1',port:0}});
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/';
try{
  for(const name of (process.env.WRITE_ENGINES || 'chromium,webkit').split(',')){
    const browser=await ({chromium,webkit})[name].launch(name==='webkit'?{executablePath:process.env.WRITE_WEBKIT}:
      {args:['--enable-unsafe-webgpu','--enable-unsafe-swiftshader','--use-angle=swiftshader','--enable-features=Vulkan','--use-vulkan=swiftshader']});
    try{
      const page=await browser.newPage({viewport:{width:390,height:760},deviceScaleFactor:3,hasTouch:true,isMobile:true});
      await enter(page,url);await page.locator('.paper.ready').waitFor();
      if(name==='chromium')await page.waitForFunction(()=>document.querySelector('.paper').dataset.renderer==='webgpu-worker');
      const board=await page.evaluate(()=>{
        const notes=Array.from({length:100},(_,i)=>({id:'note-'+i,tool:'text',x:24,y:i*49,width:340,size:19,color:'#282828',text:'测试画布连续平移 '+i}));
        const stamps=[];
        for(let i=0;i<12;i++)stamps.push({id:'zz-stamp-'+i,tool:'marker',size:14,color:'#e000c6',angle:0,
          points:[32,350].map((x,t)=>({x,y:205+i*400,p:.65,t,alt:1.57,az:0,roll:0}))});
        const img=document.createElement('canvas');img.width=img.height=4;
        img.getContext('2d').fillRect(0,0,4,4);
        return {format:'miles-write',version:4,strokes:[...notes,...stamps,
          {id:'guide',tool:'document',kind:'image',name:'guide.png',x:15,y:-100,pages:[{width:4,height:6000,image:img.toDataURL()}]}],
          view:{camera:{x:0,y:0,zoom:1},tool:'pencil',angle:35,selectedPdf:'',colors:{pencil:'#282828',marker:'#f1d53c',text:'#282828'},sizes:{pencil:7,eraser:26,marker:15,text:20}}};
      });
      await page.getByLabel('导入本机文件',{exact:true}).setInputFiles({name:'swipe.mileswrite',mimeType:'application/json',buffer:Buffer.from(JSON.stringify(board))});
      await page.getByRole('status').filter({hasText:'已恢复画板 · 113 个对象'}).waitFor();
      await page.evaluate(()=>window.paperSettled());
      const result=await page.evaluate(async()=>{
        const paper=document.querySelector('.paper'),guide=document.querySelector('img[alt="guide.png · 1"]');
        const toolbar=document.querySelector('.tools'),next=()=>new Promise(requestAnimationFrame);
        paper.setPointerCapture=()=>{};
        const send=(type,y)=>paper.dispatchEvent(new PointerEvent(type,{bubbles:true,pointerType:'touch',pointerId:83,
          buttons:type==='pointerup'?0:1,button:0,clientX:180,clientY:y}));
        const probe=document.createElement('canvas');probe.width=probe.height=1;
        const ctx=probe.getContext('2d',{willReadFrequently:true});
        function matches(viewY){
          const layer=document.querySelector('.navigation-paper') || (paper.dataset.renderer.startsWith('webgpu')?document.querySelector('.gpu-paper'):paper);
          const r=layer.getBoundingClientRect();
          const marker=205+400*Math.ceil((viewY+24-205)/400)-viewY;
          ctx.clearRect(0,0,1,1);
          ctx.drawImage(layer,Math.floor((298-r.x)*layer.width/r.width),Math.floor((marker-r.y)*layer.height/r.height),1,1,0,0,1,1);
          const [red,green,blue,alpha]=ctx.getImageData(0,0,1,1).data;
          return red>150 && green<80 && blue>120 && alpha>32;
        }
        // Cross the overscan boundary in each direction, then travel farther than a viewport in one update.
        const offsets=[35,88,155,238,335,449,569,708,855,971,890,770,620,480,325,175,60,0,1320,0];
        const missed=[],glass=[],durations=[];
        let fills=0;
        const clear=CanvasRenderingContext2D.prototype.clearRect;
        CanvasRenderingContext2D.prototype.clearRect=function(...args){
          if(this.canvas.className==='navigation-paper')fills++;
          return clear.apply(this,args);
        };
        // Measure event-to-next-frame intervals independently of the pixel readbacks.
        for(const sample of [false,true]){
          fills=0;send('pointerdown',590);
          let last=performance.now();
          for(const offset of offsets){
            send('pointermove',590-offset);await next();
            const now=performance.now();
            if(sample){
              const observed=-100-guide.getBoundingClientRect().top;
              if(Math.abs(observed-offset)>1 || !matches(observed))missed.push(offset);
              const surface=toolbar.querySelector('.glass-surface');
              glass.push((!surface || getComputedStyle(surface).visibility==='hidden') && getComputedStyle(toolbar).backgroundImage.includes('gradient'));
            }else durations.push(now-last);
            last=now;
          }
          send('pointerup',590);
          for(let i=0;i<120 && document.querySelector('.navigation-paper');i++)await next();
          await window.paperSettled();
        }
        CanvasRenderingContext2D.prototype.clearRect=clear;
        durations.sort((a,b)=>a-b);
        return {renderer:paper.dataset.renderer,frames:offsets.length,missed,fills,liveBackdrop:glass.every(Boolean),
          medianMs:Math.round(durations[Math.floor(durations.length/2)]),restored:!document.querySelector('.navigation-paper') && matches(0)};
      });
      console.log(name,JSON.stringify(result));
      if(!baseline){assert.deepEqual(result.missed,[]);assert(result.fills>0 && result.fills<result.frames);assert(result.liveBackdrop);assert(result.restored);}
    }finally{await browser.close();}
  }
}finally{await server.close();}
