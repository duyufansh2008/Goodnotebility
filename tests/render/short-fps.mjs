import assert from 'node:assert/strict';
import {chromium,webkit} from 'playwright';
import {enterRenderFixture,preview} from '../fixtures/accounts.mjs';

const server=process.env.WRITE_URL?null:await preview({preview:{host:'127.0.0.1',port:0}});
const url=process.env.WRITE_URL||'http://127.0.0.1:'+server.httpServer.address().port+'/write/';
const storage='miles-write-render-report-v1';
try{
  for(const engine of (process.env.WRITE_ENGINES||'webkit,chromium').split(',')){
    const browser=await (engine==='webkit'?webkit.launch({executablePath:process.env.WRITE_WEBKIT}):chromium.launch());
    try{
      const page=await browser.newPage({locale:'zh-CN',viewport:{width:1024,height:768},hasTouch:true,serviceWorkers:'block'});
      await page.addInitScript(key=>{
        localStorage.setItem('miles-write-render-settings-v1',JSON.stringify({recording:true,share:false}));
        const old={build:'index-0000',variant:'current',paper:'canvas2d',mode:'auto',metrics:{}};
        localStorage.setItem(key,JSON.stringify({local:{'auto/current/canvas2d/index-0000':old}}));
      },storage);
      const errors=[];
      page.on('pageerror',e=>errors.push(e.message));
      await enterRenderFixture(page,url);
      const display=page.locator('.frame-readout');
      await display.waitFor();
      assert.match(await display.innerText(),/—/);
      await page.mouse.move(400,300);
      // A short burst, then stop. No artificial 500 ms hold.
      for(let i=0;i<4;i++){
        await page.mouse.wheel(0,12);
        await page.evaluate(()=>new Promise(requestAnimationFrame));
      }
      await page.waitForFunction(()=>/浏览器 \d+ · 平移缩放 \d+ FPS/.test(document.querySelector('.frame-readout')?.textContent));
      // The pen and the gesture may use different toolbar backends.
      await page.mouse.move(320,275);
      await page.mouse.down();
      for(let i=1;i<=10;i++){
        await page.mouse.move(320+i*23,275+Math.sin(i*.7)*78);
        await page.evaluate(()=>new Promise(requestAnimationFrame));
      }
      await page.mouse.up();
      await page.waitForFunction(()=>/书写 \d+ FPS/.test(document.querySelector('.frame-readout')?.textContent));
      console.log(engine,await display.innerText());
      if(process.env.WRITE_FPS_CAPTURE)await page.screenshot({path:process.env.WRITE_FPS_CAPTURE+'-'+engine+'-live.png'});
      await page.getByRole('button',{name:'设置',exact:true}).click();
      await page.getByRole('button',{name:'性能',exact:true}).click();
      await page.locator('.frame-summary').waitFor();
      const id=await page.evaluate(()=>document.documentElement.dataset.renderBuild);
      assert((await page.locator('.report-source').innerText()).includes(id));
      const metrics=await page.evaluate(key=>Object.values(JSON.parse(localStorage.getItem(key)).local)
        .filter(g=>g.build===document.documentElement.dataset.renderBuild).map(g=>g.metrics),storage);
      for(const key of ['frameFps','navigationFps','writingFps'])assert(metrics.some(g=>g[key]?.some(n=>n>0)),key);
      const values=await page.locator('.frame-summary strong').allTextContents();
      assert.equal(values.length,3);
      assert(values.every(text=>/\d+ FPS/.test(text)));
      if(process.env.WRITE_FPS_CAPTURE){
        await page.waitForTimeout(400);
        await page.screenshot({path:process.env.WRITE_FPS_CAPTURE+'-'+engine+'-report.png'});
      }
      assert.deepEqual(errors,[]);
    }finally{await browser.close();}
  }
}finally{await server?.close();}
