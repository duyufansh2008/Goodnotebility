import assert from 'node:assert/strict';
import {chromium,webkit} from 'playwright';
import {enterRenderFixture,preview} from './accounts.mjs';
import {settingsKey} from '../src/render/preferences.mjs';

const server=process.env.WRITE_URL?null:await preview({preview:{host:'127.0.0.1',port:0}});
const url=process.env.WRITE_URL||'http://127.0.0.1:'+server.httpServer.address().port+'/write/';
try{
  for(const name of (process.env.WRITE_ENGINES||'chromium,webkit').split(',')){
    const browser=await (name==='webkit'?webkit.launch({executablePath:process.env.WRITE_WEBKIT}):chromium.launch());
    try{
      const page=await browser.newPage({locale:'zh-CN',viewport:{width:1024,height:768},hasTouch:true,deviceScaleFactor:2,serviceWorkers:'block'});
      const errors=[];
      page.on('pageerror',e=>errors.push(e.message));
      await page.addInitScript(()=>{
        Object.defineProperty(navigator,'maxTouchPoints',{value:5});
        Object.defineProperty(navigator,'userAgent',{value:'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15) AppleWebKit/605.1.15 Version/26.0 Safari/605.1.15'});
      });
      if(process.env.WRITE_NAV_MODE==='previous')await page.addInitScript(key=>{
        if(!localStorage.getItem(key))localStorage.setItem(key,JSON.stringify({mode:'previous'}));
      },settingsKey);
      await enterRenderFixture(page,url);
      const button=label=>page.getByRole('button',{name:label,exact:true});
      const toggle=page.getByRole('switch',{name:'省电模式'});
      const read=()=>page.evaluate(key=>JSON.parse(localStorage.getItem(key)||'{}'),settingsKey);
      async function settings(){
        await button('设置').click();
        await button('性能').click();
        await toggle.waitFor();
      }
      async function inspect(expected){
        await page.locator('canvas.paper.ready').waitFor();
        await page.waitForFunction(()=>document.querySelector('.tools[data-glass-ready] > canvas:not([hidden])')?.width>1);
        // The compatibility renderer temporarily starts at native DPR while
        // restoring the camera. Compare against its settled 1.5x surface.
        if(process.env.WRITE_NAV_MODE==='previous')await page.waitForFunction(()=>{
          const paper=document.querySelector('canvas.paper.ready');
          return paper && paper.width===Math.round(paper.clientWidth*devicePixelRatio*1.5);
        });
        const result=await page.evaluate(async()=>{
          const c=document.querySelector('.paper'),toolbar=document.querySelector('.tools');
          const frame=()=>new Promise(requestAnimationFrame);
          const sizes=()=>{
            const lens=toolbar.querySelector(':scope > canvas:not([hidden])');
            const box=lens.getBoundingClientRect();
            return [lens.width,lens.height,c.width,c.height,Math.round(box.width),Math.round(box.height)];
          };
          await frame();await frame();
          c.setPointerCapture=()=>{};
          const send=(kind,y)=>c.dispatchEvent(new PointerEvent('pointer'+kind,{bubbles:true,pointerType:'touch',
            pointerId:12,button:0,buttons:kind==='up'?0:1,clientX:250,clientY:y}));
          const before=sizes();
          send('down',340);
          for(let i=1;i<=8;i++){send('move',340-i*8);await frame();}
          const moving=sizes(),active=!!document.querySelector('main[data-navigating]');
          send('up',276);
          for(let i=0;i<180 && document.querySelector('main[data-navigating]');i++)await frame();
          await frame();await frame();
          return {before,moving,after:sizes(),active,settled:!document.querySelector('main[data-navigating]')};
        });
        console.log(name,expected,JSON.stringify(result));
        assert(result.active && result.settled);
        assert.deepEqual(result.before,result.after);
        assert.deepEqual(result.before.slice(2),result.moving.slice(2));
        for(const i of [0,1])assert(Math.abs(result.moving[i]-result.before[i]*expected)<=1);
      }
      await inspect(1);
      assert.equal(await page.evaluate(()=>document.documentElement.dataset.renderVariant),process.env.WRITE_NAV_MODE||'current');
      await settings();
      assert.equal(await toggle.isChecked(),false);
      await toggle.click();
      assert.equal((await read()).powerSaving,true);
      await page.reload();
      await button('性能').click();
      assert.equal(await toggle.isChecked(),true);
      if(process.env.WRITE_POWER_CAPTURE){
        await page.waitForTimeout(600);
        await page.screenshot({path:process.env.WRITE_POWER_CAPTURE+'-'+name+'-ipad.png',scale:'css'});
        await page.setViewportSize({width:390,height:844});
        await page.waitForTimeout(500);
        await page.screenshot({path:process.env.WRITE_POWER_CAPTURE+'-'+name+'-phone.png',scale:'css'});
        await page.setViewportSize({width:1024,height:768});
      }
      await button('返回画板').click();
      await inspect(.8);
      await settings();
      await toggle.click();
      assert.equal((await read()).powerSaving,false);
      await button('返回画板').click();
      await inspect(1);
      assert.deepEqual(errors,[]);
    }finally{await browser.close();}
  }
}finally{await server?.close();}
