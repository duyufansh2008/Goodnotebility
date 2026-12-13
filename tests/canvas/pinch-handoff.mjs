import assert from 'node:assert/strict';
import {PDFDocument,rgb} from 'pdf-lib';
import {chromium,webkit} from 'playwright';
import {enterRenderFixture,preview} from '../fixtures/accounts.mjs';

const server=process.env.WRITE_URL?null:await preview({build:{outDir:process.env.WRITE_BASE_DIST || 'dist'},preview:{host:'127.0.0.1',port:0}});
const url=process.env.WRITE_URL||'http://127.0.0.1:'+server.httpServer.address().port+'/write/';
const book=await PDFDocument.create();
for(let i=1;i<=45;i++){
  const p=book.addPage([600,800]);
  p.drawText('Page '+i,{x:55,y:680});
  p.drawRectangle({x:230,y:380,width:140,height:40,color:rgb(.8,.9,1)});
}
const pdf=Buffer.from(await book.save());
try{
  for(const name of (process.env.WRITE_ENGINES||'chromium,webkit').split(',')){
    const browser=await ({chromium,webkit})[name].launch(name==='webkit'?{executablePath:process.env.WRITE_WEBKIT}:
      {args:['--enable-unsafe-webgpu','--enable-unsafe-swiftshader','--use-angle=swiftshader','--enable-features=Vulkan','--use-vulkan=swiftshader']});
    try{
      const page=await browser.newPage({locale:'zh-CN',viewport:{width:1024,height:768},hasTouch:true,deviceScaleFactor:2,serviceWorkers:'block'});
      const errors=[];
      page.on('pageerror',e=>errors.push(e.message));
      // Make the period between the last pinch update and worker completion observable.
      await page.route('**/paper.worker-*.js',async route=>{
        const response=await route.fetch();
        await route.fulfill({response,body:`
          const send=self.postMessage.bind(self);
          self.postMessage=(m,...args)=>m?.type==='drawn'?setTimeout(()=>send(m,...args),220):send(m,...args);
        `+await response.text()});
      });
      await enterRenderFixture(page,url);
      if(name==='chromium')await page.waitForFunction(()=>document.querySelector('.paper').dataset.renderer==='webgpu-worker');
      const button=label=>page.getByRole('button',{name:label,exact:true});
      await page.getByLabel('导入本机文件',{exact:true}).setInputFiles({name:'Pinch.pdf',mimeType:'application/pdf',buffer:pdf});
      await button('添加到当前画板').click();
      await button('确认放置').click();
      await page.waitForFunction(()=>document.querySelector('.document-page > canvas')?.width);
      await page.evaluate(()=>window.paperSettled());
      const result=await page.evaluate(async()=>{
        const paper=document.querySelector('.paper'),guide=document.querySelector('.document-page');
        paper.setPointerCapture=()=>{};
        const fire=(type,id,x,y,pen=false)=>paper.dispatchEvent(new PointerEvent('pointer'+type,{bubbles:true,
          pointerId:id,pointerType:pen?'pen':'touch',button:0,buttons:type==='up'?0:1,pressure:.85,clientX:x,clientY:y}));
        const next=()=>new Promise(requestAnimationFrame);
        const target=()=>{
          const b=guide.getBoundingClientRect();
          return [b.left+b.width/2,b.top+b.height/2];
        };
        const [cx,cy]=target();
        fire('down',3,cx-40,cy,true);fire('move',3,cx,cy,true);fire('up',3,cx+40,cy,true);
        await window.paperSettled();
        let frames=0,handoffs=0;
        const misses=[];
        function check(stage){
          const [x,y]=target(),layer=window.navigationTile(x,y);
          const nav=document.querySelector('main[data-navigating]');
          const canvas=nav?layer:paper.dataset.renderer.startsWith('webgpu')?document.querySelector('.gpu-paper'):paper;
          if(nav && stage==='waiting')handoffs++;
          frames++;
          if(canvas){
            const box=canvas.getBoundingClientRect(),k=canvas.width/box.width;
            const ctx=nav?canvas.getContext('2d'):window.paperPixels(paper);
            const data=ctx.getImageData(Math.floor((x-box.x)*k)-2,Math.floor((y-box.y)*k)-2,5,5).data;
            if(data.some((a,i)=>i%4===3 && a>20))return;
          }
          misses.push([stage,frames,Math.round(x),Math.round(y)]);
        }
        check('before');
        let x=cx,y=cy;
        let interrupted=0;
        for(const end of [.42,2.45,.62]){
          const finger=(type,d)=>{fire(type,1,x-d,y);fire(type,2,x+d,y);};
          finger('down',110);
          for(const scale of [.90,.51,.28,.87,1.16,end]){
            x+=5;y-=4;
            finger('move',110*scale);
            await next();check('moving');
          }
          finger('up',110*end);
          // Begin the next gesture while the previous result is still in flight.
          if(end===.42){
            await next();check('first release');
            if(document.querySelector('main[data-navigating]'))interrupted++;
            continue;
          }
          for(let n=0;n<90 && document.querySelector('main[data-navigating]');n++){
            await next();check('waiting');
          }
          await window.paperSettled();check('settled');
        }
        return {frames,handoffs,interrupted,misses};
      });
      console.log(name,JSON.stringify(result));
      assert.deepEqual(errors,[]);
      if(name==='chromium')assert(result.handoffs>0 && result.interrupted>0);
      assert.deepEqual(result.misses,[]);
    }finally{await browser.close();}
  }
}finally{await server?.close();}
