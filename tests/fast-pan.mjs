import assert from 'node:assert/strict';
import {chromium,webkit} from 'playwright';
import {PNG} from 'playwright-core/lib/utilsBundle';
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
            if(this.canvas.classList.contains('live-lenses') && image.width*image.height>32000)uploads++;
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
            if(base.hidden){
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
            const [red,,blue,alpha]=sample(worldY-offset-r.y);
            if(!(alpha>=128 && (i%2 ? blue-red : red-blue)>40))return false;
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
              if(!glassMatches(offset))glassMisses.push(offset);
            }else if(!i){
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
        return {renderer:paper.dataset.renderer,frames:offsets.length,missed,fills,glassMisses,inkChecks,firstMoves,firstFills,firstUploads,
          p95Ms:Math.round(durations[Math.floor(durations.length*.95)]),
          medianMs:Math.round(durations[Math.floor(durations.length/2)]),restored:!document.querySelector('main[data-navigating]') && matches(0)};
      });
      console.log(name,JSON.stringify(result));
      if(!baseline){
        assert.deepEqual(result.missed,[]);assert.deepEqual(result.glassMisses,[]);assert(result.inkChecks>0);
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
        const x=Math.round(rect.left+rect.width/2)-7,y=24+48*Math.ceil((rect.top+80+135-24)/48)-135;
        const inside=(y*shot.width+x)*4,outside=(y*shot.width+Math.round(rect.left)-12)*4;
        assert(shot.data[inside+1]>shot.data[outside+1]+12,'the visible lens tints the passing band');
      }
    }finally{await browser.close();}
  }
}finally{await server.close();}
