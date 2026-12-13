import assert from 'node:assert/strict';
import {chromium,webkit} from 'playwright';
import {enter,installPaperReader,preview} from '../fixtures/accounts.mjs';

const server=await preview({preview:{host:'127.0.0.1',port:0}});
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/';

async function stroke(page,x,y){
  await page.locator('.paper').evaluate((paper,{x,y})=>{
    paper.setPointerCapture=()=>{};
    for(const [type,dx] of [['pointerdown',0],['pointermove',22],['pointermove',46],['pointerup',46]]){
      paper.dispatchEvent(new PointerEvent(type,{bubbles:true,button:0,buttons:type==='pointerup'?0:1,
        pointerType:'pen',pointerId:91,pressure:.8,clientX:x+dx,clientY:y}));
    }
  },{x,y});
}

try{
  for(const name of (process.env.WRITE_ENGINES || 'chromium,webkit').split(',')){
    const browser=await ({chromium,webkit})[name].launch(name==='webkit'?{executablePath:process.env.WRITE_WEBKIT}:
      {args:['--enable-unsafe-webgpu','--enable-unsafe-swiftshader','--use-angle=swiftshader','--enable-features=Vulkan','--use-vulkan=swiftshader']});
    try{
      const context=await browser.newContext({viewport:{width:900,height:620},hasTouch:true,deviceScaleFactor:2});
      const page=await context.newPage();
      await enter(page,url);
      await stroke(page,210,170);
      const writer=await context.newPage();
      await installPaperReader(writer);await writer.goto(url+'open.html');await writer.locator('.library [data-board]').first().click();await writer.locator('.paper.ready').waitFor();
      await stroke(writer,480,300);await stroke(writer,680,460);
      await writer.evaluate(()=>window.paperSettled());
      await page.bringToFront();

      // Ensure the settled view already shows all three pencil strokes before touching it.
      await page.waitForFunction(()=>{
        const paper=document.querySelector('.paper');
        const ctx=window.paperPixels(paper),sx=ctx.canvas.width/paper.clientWidth,sy=ctx.canvas.height/paper.clientHeight;
        return [[228,170],[498,300],[698,460]].every(([x,y])=>
          ctx.getImageData(Math.floor((x-2)*sx),Math.floor((y-2)*sy),Math.ceil(4*sx),Math.ceil(4*sy)).data.some((v,i)=>i%4===3 && v>64));
      });
      const samples=await page.evaluate(async()=>{
        const paper=document.querySelector('.paper');
        paper.setPointerCapture=()=>{};
        const next=()=>new Promise(requestAnimationFrame);
        function send(type,dx,dy){
          paper.dispatchEvent(new PointerEvent(type,{bubbles:true,button:0,buttons:type==='pointerup'?0:1,
            pointerType:'touch',pointerId:82,clientX:350+dx,clientY:350+dy}));
        }
        function read(dx,dy){
          const navigating=!!document.querySelector('main[data-navigating] .navigation-paper');
          return [[228,170],[498,300],[698,460]].map(([x,y])=>{
            const tile=window.navigationTile(x+dx,y+dy);
            if(navigating && !tile)return false;
            const r=(tile || paper).getBoundingClientRect();
            const ctx=tile?tile.getContext('2d'):window.paperPixels(paper);
            const sx=ctx.canvas.width/r.width,sy=ctx.canvas.height/r.height;
            return ctx.getImageData(Math.floor((x+dx-2-r.x)*sx),Math.floor((y+dy-2-r.y)*sy),
              Math.ceil(4*sx),Math.ceil(4*sy)).data.some((v,i)=>i%4===3 && v>64);
          });
        }
        send('pointerdown',0,0);
        const frames=[];
        for(const [dx,dy] of [[5,4],[20,18],[-35,-20],[0,0]]){
          send('pointermove',dx,dy);await next();
          if(!document.querySelector('main[data-navigating] .navigation-paper'))throw Error('Drag never reached the navigation layer');
          frames.push(read(dx,dy));
        }
        send('pointerup',0,0);
        for(let i=0;i<180 && document.querySelector('main[data-navigating] .navigation-paper');i++)await next();
        if(document.querySelector('main[data-navigating] .navigation-paper'))throw Error('The settled ink layer never took over');
        await window.paperSettled();frames.push(read(0,0));
        return frames;
      });
      assert(samples.every(row=>row.every(Boolean)),name+' ink during drag and after release '+JSON.stringify(samples));
      console.log(name+' kept local and synchronized ink visible through drag, reversal and release');
    }finally{await browser.close();}
  }
}finally{await server.close();}
