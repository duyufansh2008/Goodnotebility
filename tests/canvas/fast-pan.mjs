import assert from 'node:assert/strict';
import {chromium,webkit} from 'playwright';
import {PNG} from 'playwright-core/lib/utilsBundle';
import {enter,preview} from '../fixtures/accounts.mjs';

const baseline=process.env.WRITE_BASE_DIST;
const server=await preview({build:{outDir:baseline || 'dist'},preview:{host:'127.0.0.1',port:0}});
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/';
try{
  for(const name of (process.env.WRITE_ENGINES || 'chromium,webkit').split(',')){
    const browser=await ({chromium,webkit})[name].launch(name==='webkit'?{executablePath:process.env.WRITE_WEBKIT}:
      {args:['--enable-unsafe-webgpu','--enable-unsafe-swiftshader','--use-angle=swiftshader','--enable-features=Vulkan','--use-vulkan=swiftshader']});
    try{
      const page=await browser.newPage({locale:'zh-CN',viewport:{width:390,height:760},deviceScaleFactor:3,hasTouch:true,isMobile:true});
      if(!baseline && name==='chromium' && process.env.WRITE_GLASS_BACKEND==='webgpu'){
        await page.addInitScript(()=>{if(window.GPUAdapterInfo)Object.defineProperty(GPUAdapterInfo.prototype,'isFallbackAdapter',{get:()=>false});});
      }
      if(process.env.WRITE_NAV_MODE==='previous')await page.addInitScript(()=>{
        localStorage.setItem('miles-write-render-settings-v1',JSON.stringify({mode:'previous'}));
      });
      await enter(page,url);await page.locator('.paper.ready').waitFor();
      if(name==='chromium' && process.env.WRITE_NAV_MODE!=='previous')
        await page.waitForFunction(()=>document.querySelector('.paper').dataset.renderer==='webgpu-worker');
      else await page.waitForFunction(()=>['canvas2d','webgpu','webgpu-worker'].includes(document.querySelector('.paper')?.dataset.renderer));
      if(!baseline && process.env.WRITE_GLASS_BACKEND==='webgpu'){
        await page.waitForFunction(()=>document.documentElement.dataset.glassRenderer==='webgpu');
      }
      const board=await page.evaluate(()=>{
        const notes=Array.from({length:100},(_,i)=>({id:'note-'+i,tool:'text',x:24,y:i*49,width:340,size:19,color:'#282828',text:'测试画布连续平移 '+i}));
        const stamps=[];
        for(let i=0;i<12;i++)stamps.push({id:'zz-stamp-'+i,tool:'marker',size:14,color:'#10ed3a',angle:0,
          points:[32,385].map((x,t)=>({x,y:205+i*400,p:.65,t,alt:1.57,az:0,roll:0}))});
        const img=document.createElement('canvas');img.width=4;img.height=6000;
        const stripes=img.getContext('2d');
        for(let y=0;y<img.height;y+=48){
          stripes.fillStyle=y%96===0?'#e92424':'#154ee8';
          stripes.fillRect(0,y,4,48);
        }
        return {format:'miles-write',version:4,strokes:[...notes,...stamps,
          {id:'guide',tool:'document',kind:'image',name:'guide.png',x:15,y:-100,pages:[{width:382,height:6000,image:img.toDataURL()}]}],
          view:{camera:{x:0,y:0,zoom:1},tool:'pencil',angle:35,selectedPdf:'',colors:{pencil:'#282828',marker:'#f1d53c',text:'#282828'},sizes:{pencil:7,eraser:26,marker:15,text:20}}};
      });
      await page.getByLabel('导入本机文件',{exact:true}).setInputFiles({name:'swipe.mileswrite',mimeType:'application/json',buffer:Buffer.from(JSON.stringify(board))});
      await page.getByRole('status').filter({hasText:'已恢复画板 · 113 个对象'}).waitFor();
      await page.evaluate(()=>window.paperSettled());
      await page.locator('.tools[data-glass-ready] > .glass-surface').waitFor({state:'attached'});
      // Measure frame scheduling without forcing GPU pixel readback or instrumenting draw calls.
      const timing=await page.evaluate(async()=>{
        const paper=document.querySelector('.paper'),next=()=>new Promise(requestAnimationFrame);
        paper.setPointerCapture=()=>{};
        const fire=(type,y)=>paper.dispatchEvent(new PointerEvent(type,{bubbles:true,pointerType:'touch',
          pointerId:87,buttons:type==='pointerup'?0:1,button:0,clientX:195,clientY:y}));
        const intervals=[],first=[];
        for(let run=0;run<3;run++){
          const offsets=[...Array.from({length:32},(_,i)=>(i+1)*30),...Array.from({length:32},(_,i)=>(31-i)*30)];
          fire('pointerdown',590);let last=await next();
          for(const offset of offsets){
            fire('pointermove',590-offset);
            const now=await next();intervals.push(now-last);
            if(intervals.length%64===1)first.push(Math.round(now-last));
            last=now;
          }
          fire('pointerup',590);
          for(let i=0;i<180 && document.querySelector('main[data-navigating]');i++)await next();
          if(document.querySelector('main[data-navigating]'))throw Error('Gesture never settled');
          await window.paperSettled();
        }
        intervals.sort((a,b)=>a-b);
        return {samples:intervals.length,first,median:Math.round(intervals[Math.floor(intervals.length*.5)]),
          p95:Math.round(intervals[Math.floor(intervals.length*.95)]),p99:Math.round(intervals[Math.floor(intervals.length*.99)]),over33:intervals.filter(ms=>ms>33.34).length};
      });
      console.log(name,'frame timing',JSON.stringify(timing));
      const pinchTiming=await page.evaluate(async()=>{
        const paper=document.querySelector('.paper'),next=()=>new Promise(requestAnimationFrame);
        const fire=(type,id,x)=>paper.dispatchEvent(new PointerEvent(type,{bubbles:true,pointerType:'touch',
          pointerId:id,button:0,buttons:type==='pointerup'?0:1,clientX:x,clientY:250}));
        const intervals=[];
        let replaced=0,attached=0;
        for(let run=0;run<2;run++){
          let previous=new Set(document.querySelectorAll('.navigation-paper canvas'));
          // Start outside the image with one finger. Two contacts on it resize the file.
          fire('pointerdown',91,10);fire('pointerdown',92,380);
          let last=await next();
          for(let step=1;step<=64;step++){
            const half=185*(1+.63*Math.sin(Math.PI*step/32));
            fire('pointermove',91,195-half);fire('pointermove',92,195+half);
            const now=await next();intervals.push(now-last);last=now;
            const visible=new Set(document.querySelectorAll('.navigation-paper canvas'));
            for(const canvas of visible)if(!previous.has(canvas))attached++;
            if(previous.size && ![...previous].some(canvas=>visible.has(canvas)))replaced++;
            previous=visible;
          }
          fire('pointerup',92,380);fire('pointerup',91,10);
          for(let limit=0;limit<180 && document.querySelector('main[data-navigating]');limit++)await next();
          if(document.querySelector('main[data-navigating]'))throw Error('Pinch never settled');
          await window.paperSettled();
        }
        intervals.sort((a,b)=>a-b);
        const fps=1000*intervals.length/intervals.reduce((sum,value)=>sum+value,0);
        return {frames:intervals.length,attached,replaced,fps:Math.round(fps*10)/10,
          median:Math.round(intervals[Math.floor(intervals.length*.5)]),p95:Math.round(intervals[Math.floor(intervals.length*.95)])};
      });
      console.log(name,'pinch timing',JSON.stringify(pinchTiming));

      const result=await page.evaluate(async()=>{
        const paper=document.querySelector('.paper'),guide=document.querySelector('img[alt="guide.png · 1"]');
        const toolbar=document.querySelector('.tools'),next=()=>new Promise(requestAnimationFrame);
        paper.setPointerCapture=()=>{};
        const send=(type,y)=>paper.dispatchEvent(new PointerEvent(type,{bubbles:true,pointerType:'touch',pointerId:83,
          buttons:type==='pointerup'?0:1,button:0,clientX:180,clientY:y}));
        const probe=document.createElement('canvas');probe.width=probe.height=1;
        const ctx=probe.getContext('2d',{willReadFrequently:true});
        function matches(viewY){
          const marker=205+400*Math.ceil((viewY+24-205)/400)-viewY;
          const layer=document.querySelector('main[data-navigating] .navigation-paper')?window.navigationTile(298,marker):
            (paper.dataset.renderer.startsWith('webgpu')?document.querySelector('.gpu-paper'):paper);
          if(!layer)return false;
          const r=layer.getBoundingClientRect();
          ctx.clearRect(0,0,1,1);
          ctx.drawImage(layer,Math.floor((298-r.x)*layer.width/r.width),Math.floor((marker-r.y)*layer.height/r.height),1,1,0,0,1,1);
          const [red,green,blue,alpha]=ctx.getImageData(0,0,1,1).data;
          return green>160 && red<90 && blue<120 && alpha>32;
        }
        // Cross the overscan boundary in each direction, then travel farther than a viewport in one update.
        const offsets=[35,88,155,238,335,449,569,708,855,971,890,770,620,480,325,175,60,0,1320,0];
        const missed=[],glassMisses=[],durations=[],firstMoves=[],firstFills=[],firstUploads=[];
        let uploads=0,inkChecks=0,pixels=false,strip;
        const proto=window.WebGL2RenderingContext?.prototype,draw=proto?.drawArrays,upload=proto?.texImage2D,sub=proto?.texSubImage2D;
        if(proto){
          proto.texImage2D=function(...args){
            if(this.canvas.classList.contains('live-lenses'))uploads++;
            return upload.apply(this,args);
          };
          proto.texSubImage2D=function(...args){
            const image=args.at(-1);
            const area=args.length===9?args[4]*args[5]:image.width*image.height;
            if(this.canvas.classList.contains('live-lenses') && area>32000)uploads++;
            return sub.apply(this,args);
          };
          proto.drawArrays=function(...args){
            const result=draw.apply(this,args);
            // The compositor may discard a WebGL drawing buffer immediately after presentation.
            // Inspect the submitted pixels here, only during the separate visual pass.
            if(pixels && this.canvas.parentElement===toolbar && this.canvas.classList.contains('live-lenses')){
              const h=this.drawingBufferHeight;
              strip=new Uint8Array(h*4);
              this.readPixels(Math.floor(this.drawingBufferWidth/2),0,1,h,this.RGBA,this.UNSIGNED_BYTE,strip);
            }
            return result;
          };
        }
        let fills=0;
        const clear=CanvasRenderingContext2D.prototype.clearRect;
        CanvasRenderingContext2D.prototype.clearRect=function(...args){
          if(this.canvas.className==='navigation-paper' && args[2]===this.canvas.width && args[3]===this.canvas.height)fills++;
          return clear.apply(this,args);
        };
        function glassMatches(offset){
          const base=toolbar.querySelector(':scope > .glass-surface');
          const surface=base.hidden?toolbar.querySelector('.live-lenses:not([hidden])'):base;
          if(!surface || getComputedStyle(surface).visibility!=='visible' || !toolbar.hasAttribute('data-glass-ready'))return false;
          // The centres of broad red/blue bands avoid the lens bevel and the ink probes.
          const r=surface.getBoundingClientRect(),tool=toolbar.getBoundingClientRect(),x=tool.x+tool.width/2-r.x;
          function sample(y){
            if(base.hidden && surface.dataset.renderer!=='webgpu'){
              if(!strip)return [];
              const k=(surface.height-1-Math.floor(y*surface.height/r.height))*4;
              return strip.subarray(k,k+4);
            }
            ctx.clearRect(0,0,1,1);
            ctx.drawImage(surface,Math.floor(x*surface.width/r.width),Math.floor(y*surface.height/r.height),1,1,0,0,1,1);
            return ctx.getImageData(0,0,1,1).data;
          }
          const from=Math.ceil((tool.y+55+100+offset-24)/48);
          for(let i=from;i<from+4;i++){
            const worldY=24+i*48-100;
            if(Math.abs((worldY-205)-400*Math.round((worldY-205)/400))<10)continue;
            const [red,green,blue,alpha]=sample(worldY-offset-r.y);
            if(!(alpha>=128 && (i%2 ? blue-red : red-blue)>40)){
              glassSamples.push({offset,backend:surface.dataset.renderer,rgba:[red,green,blue,alpha],expected:i%2?'blue':'red'});return false;
            }
          }
          const marker=205+400*Math.ceil((tool.y+55+offset-205)/400)-offset;
          if(marker<tool.bottom-20){
            inkChecks++;
            const green=sample(marker-r.y)[1],beside=sample(marker-r.y+16)[1];
            if(!(green>beside+20))return false;
          }
          return true;
        }
        // The third drag follows a new pencil stroke without waiting for idle preparation.
        for(const run of ['cold','repeat','edited','pixels']){
          if(run==='edited'){
            for(const type of ['pointerdown','pointerup'])paper.dispatchEvent(new PointerEvent(type,{bubbles:true,pointerType:'pen',
              pointerId:84,buttons:type==='pointerup'?0:1,button:0,clientX:70,clientY:550,pressure:.65}));
          }
          pixels=run==='pixels';fills=uploads=0;
          const start=performance.now();
          send('pointerdown',590);
          let last=start;
          for(const [i,offset] of offsets.entries()){
            strip=undefined;send('pointermove',590-offset);await next();
            const now=performance.now();
            if(run==='pixels'){
              const observed=-100-guide.getBoundingClientRect().top;
              if(Math.abs(observed-offset)>1 || !matches(observed))missed.push(offset);
              // Only WebGL's draw hook can inspect the just-submitted framebuffer.
              // The WebGPU swap-chain texture expires independently of the displayed image.
              if(toolbar.querySelector('.live-lenses')?.dataset.renderer!=='webgpu' && !glassMatches(offset))glassMisses.push(offset);
            }else if(!i){
              const layer=document.querySelector('main[data-navigating] .navigation-paper');
              if(layer?.tagName==='DIV' && layer.querySelector('canvas')?.width!==512)
                throw Error('Expected resident 512px scene tiles on the first move');
              if(Math.abs(-100-guide.getBoundingClientRect().top-offset)>1)missed.push(run);
              firstMoves.push(Math.round(now-start));firstFills.push(fills);firstUploads.push(uploads);
            }else durations.push(now-last);
            last=now;
          }
          send('pointerup',590);
          for(let i=0;i<120 && document.querySelector('main[data-navigating]');i++)await next();
          await window.paperSettled();
        }
        if(proto){proto.drawArrays=draw;proto.texImage2D=upload;proto.texSubImage2D=sub;}
        CanvasRenderingContext2D.prototype.clearRect=clear;
        durations.sort((a,b)=>a-b);
        return {renderer:paper.dataset.renderer,atlasRenderer:toolbar.querySelector('.live-lenses')?.dataset.renderer,atlasReason:toolbar.querySelector('.live-lenses')?.dataset.rendererReason,frames:offsets.length,missed,fills,glassMisses,inkChecks,firstMoves,firstFills,firstUploads,
          p95Ms:Math.round(durations[Math.floor(durations.length*.95)]),
          medianMs:Math.round(durations[Math.floor(durations.length/2)]),restored:!document.querySelector('main[data-navigating]') && matches(0)};
      });
      console.log(name,JSON.stringify(result));
      if(!baseline){
        assert(pinchTiming.replaced<=12,'pinch keeps tiles between coarse zoom steps');
        if(process.env.WRITE_GLASS_BACKEND==='webgpu')assert.equal(result.atlasRenderer,'webgpu');
        else if(process.env.WRITE_NAV_MODE!=='previous')assert(['webgpu','webgl2'].includes(result.atlasRenderer));
        assert.deepEqual(result.missed,[]);assert.deepEqual(result.glassMisses,[]);if(result.atlasRenderer!=='webgpu')assert(result.inkChecks>0);
        assert.deepEqual(result.firstFills,[0,0,0]);assert.deepEqual(result.firstUploads,[0,0,0]);assert(result.restored);
        // Check the browser's composited output while the finger remains down, including stacking and opacity.
        const rect=await page.evaluate(async()=>{
          const c=document.querySelector('.paper');
          for(const [type,y] of [['pointerdown',590],['pointermove',555]])c.dispatchEvent(new PointerEvent(type,{
            bubbles:true,pointerType:'touch',pointerId:85,buttons:1,button:0,clientX:180,clientY:y}));
          await new Promise(requestAnimationFrame);
          return document.querySelector('.tools').getBoundingClientRect().toJSON();
        });
        const shot=PNG.sync.read(await page.screenshot({scale:'css'}));
        const marker=(170*shot.width+298)*4;
        assert(shot.data[marker+1]>shot.data[marker-10*shot.width*4+1]+45,'freshly composited ink must be visible during drag');
        const tileDensity=await page.evaluate(()=>{
          const tile=window.navigationTile(298,170);
          return tile.width/tile.getBoundingClientRect().width;
        });
        assert.equal(await page.locator('.navigation-paper').evaluate(layer=>layer.tagName),'DIV');
        assert(tileDensity>=2.95,'native tile density on a 3x screen, got '+tileDensity);
        function glassBands(image,offset){
          const x=Math.round(rect.left+rect.width/2)-7;
          const firstBand=Math.ceil((rect.top+55+100+offset-24)/48);
          let bands=0;
          for(let i=firstBand;i<firstBand+4;i++){
            const y=24+i*48-100-offset;
            if(Math.abs((y+offset-205)-400*Math.round((y+offset-205)/400))<10)continue;
            const at=(Math.round(y)*image.width+x)*4;
            if((i%2?image.data[at+2]-image.data[at]:image.data[at]-image.data[at+2])>30)bands++;
          }
          return bands;
        }
        assert(glassBands(shot,35)>=2,'the first composited frame refracts the current camera');
        const inkInGlass=(170*shot.width+Math.round(rect.left+rect.width/2)-7)*4;
        assert(shot.data[inkInGlass+1]>shot.data[inkInGlass-16*shot.width*4+1]+20,'refraction includes ink on the first frame');
        if(result.atlasRenderer==='webgpu'){
          for(const offset of [155,449,971]){
            await page.evaluate(async offset=>{
              document.querySelector('.paper').dispatchEvent(new PointerEvent('pointermove',{
                bubbles:true,pointerType:'touch',pointerId:85,buttons:1,button:0,clientX:180,clientY:590-offset}));
              await new Promise(requestAnimationFrame);
            },offset);
            const navigated=PNG.sync.read(await page.screenshot({scale:'css'}));
            assert(glassBands(navigated,offset)>=2,'composited refraction stays aligned at '+offset);
          }
        }
        await page.evaluate(async()=>{
          const paper=document.querySelector('.paper'),next=()=>new Promise(requestAnimationFrame);
          const fire=(type,id,x,y)=>paper.dispatchEvent(new PointerEvent(type,{bubbles:true,pointerType:'touch',
            pointerId:id,buttons:type==='pointerup'?0:1,button:0,clientX:x,clientY:y}));
          fire('pointerup',85,180,555);
          for(let i=0;i<180 && document.querySelector('main[data-navigating]');i++)await next();
          if(document.querySelector('main[data-navigating]'))throw Error('Gesture never settled');
          fire('pointerdown',88,10,250);fire('pointerdown',89,290,250);
          fire('pointermove',88,-25,250);fire('pointermove',89,325,250);await next();
        });
        const point=await page.evaluate(()=>{
          const image=document.querySelector('img[alt="guide.png · 1"]').getBoundingClientRect();
          const scale=image.width/382;
          return {x:Math.round(image.left+(298-15)*scale),y:Math.round(image.top+(205+100)*scale),scale};
        });
        assert(point.scale>1.2,'two contacts must zoom the document and ink');
        const pinch=PNG.sync.read(await page.screenshot({scale:'css'}));
        const k=(point.y*pinch.width+point.x)*4;
        assert(pinch.data[k+1]>pinch.data[k-15*pinch.width*4+1]+45,'ink stays aligned with the document under pinch zoom');
        await page.evaluate(()=>{
          const e=new PointerEvent('pointerup',{bubbles:true,pointerType:'touch',pointerId:89,clientX:325,clientY:250});
          document.querySelector('.paper').dispatchEvent(e);
          const other=new PointerEvent('pointerup',{bubbles:true,pointerType:'touch',pointerId:88,clientX:-25,clientY:250});
          document.querySelector('.paper').dispatchEvent(other);
        });
        await page.waitForFunction(()=>!document.querySelector('main[data-navigating]'));
        await page.evaluate(()=>window.paperSettled());
        const settled=PNG.sync.read(await page.screenshot({scale:'css'}));
        assert(settled.data[k+1]>settled.data[k-15*settled.width*4+1]+45,'the full resolution handoff preserves ink alignment');

      }
    }finally{await browser.close();}
  }
}finally{await server.close();}
