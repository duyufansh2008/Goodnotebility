import assert from 'node:assert/strict';
import {chromium,devices,webkit} from 'playwright';
import {PDFDocument} from 'pdf-lib';
import {enterRenderFixture,preview} from '../fixtures/accounts.mjs';
import {settingsKey} from '../../src/render/preferences.mjs';

const server=process.env.WRITE_URL?null:await preview({preview:{host:'127.0.0.1',port:0}});
const url=process.env.WRITE_URL || 'http://127.0.0.1:'+server.httpServer.address().port+'/write/';
const mode=process.env.WRITE_NAV_MODE || 'current';
const pdf=await PDFDocument.create();
for(let i=0;i<3;i++)pdf.addPage([300,360]).drawText('Paper '+(i+1));
const bytes=Buffer.from(await pdf.save());
try{
  for(const name of (process.env.WRITE_ENGINES || 'chromium,webkit').split(',')){
    const browser=await ({chromium,webkit})[name].launch(name==='webkit'?{executablePath:process.env.WRITE_WEBKIT}:{});
    try{
      const phone=await browser.newPage({...devices['iPhone 13'],locale:'zh-CN',serviceWorkers:'block'});
      const errors=[];
      phone.on('pageerror',e=>errors.push(e.message));
      await phone.addInitScript(({key,variant})=>{
        if(!localStorage.getItem(key))localStorage.setItem(key,JSON.stringify({mode:variant==='previous'?'previous':'auto',share:false,recording:true}));
        // Observe actual contexts and transient mount/unmount, including the first paint.
        window.glassWork=[];
        const get=HTMLCanvasElement.prototype.getContext;
        HTMLCanvasElement.prototype.getContext=function(id,...args){
          if(id.startsWith('webgl'))window.glassWork.push(id);
          return get.call(this,id,...args);
        };
        const glass='[data-glass-host],[data-glass-ready],.glass-surface,.live-lenses,.glass-slider canvas,.finger-writing canvas,[data-sweep-band]';
        new MutationObserver(records=>{
          for(const row of records)for(const el of row.addedNodes)
            if(el.nodeType===1 && (el.matches(glass)||el.querySelector(glass)))window.glassWork.push(el.nodeName);
        }).observe(document,{childList:true,subtree:true});
      },{key:settingsKey,variant:mode});
      const shot=async (page,label)=>{
        if(!process.env.WRITE_POWER_CAPTURE)return;
        await page.waitForTimeout(360);
        await page.screenshot({path:process.env.WRITE_POWER_CAPTURE+'-'+name+'-'+label+'.png',scale:'css'});
      };
      const plain=async page=>{
        assert.deepEqual(await page.evaluate(()=>window.glassWork),[]);
        assert(await page.locator('html[data-power-saving]').count());
        assert.equal(await page.locator('.material').evaluateAll(nodes=>nodes.some(el=>{
          const css=getComputedStyle(el);
          return (css.backdropFilter||css.webkitBackdropFilter||'none')!=='none';
        })),false);
      };
      const button=(page,label)=>page.getByRole('button',{name:label,exact:true});
      const settings=async page=>{
        await button(page,'设置').tap();
        await button(page,'性能').tap();
        await page.getByRole('switch',{name:'省电模式'}).waitFor();
      };
      // Power changes reload the settings route, which then returns to the library.
      async function reopenBoard(page){
        await button(page,'返回主页').tap();
        await page.locator('.library [data-board]').first().tap();
        await page.locator('canvas.paper.ready').waitFor();
      }
      async function change(page,enabled){
        const toggle=page.getByRole('switch',{name:'省电模式'});
        assert.equal(await toggle.isChecked(),!enabled);
        await Promise.all([page.waitForEvent('load'),toggle.tap()]);
        await toggle.waitFor();
        assert.equal(await toggle.isChecked(),enabled);
        assert.equal(await page.evaluate(key=>JSON.parse(localStorage.getItem(key)).powerSaving,settingsKey),enabled);
        assert.equal(await page.locator('html[data-power-saving]').count(),Number(enabled));
      }
      await enterRenderFixture(phone,url);
      assert.equal(await phone.locator('html').getAttribute('data-render-variant'),mode);
      await plain(phone);
      const paper=phone.locator('canvas.paper.ready');
      const size=()=>paper.evaluate(c=>[c.width,c.height]);
      const original=await size();
      await button(phone,'铅笔').tap();
      const slider=phone.getByRole('slider',{name:'铅笔粗细'}),finger=phone.getByRole('switch',{name:'手指书写'});
      await finger.tap();
      assert(await finger.isChecked());
      await shot(phone,'pen');
      const rect=await slider.boundingBox();
      await phone.mouse.move(rect.x+40,rect.y+rect.height/2);
      await phone.mouse.down();
      await phone.mouse.move(rect.x+rect.width*.7,rect.y+rect.height/2,{steps:5});
      const value=Number(await slider.inputValue());
      assert(value>5);
      await phone.mouse.up();
      await slider.waitFor({state:'hidden'});
      assert.equal(await button(phone,'铅笔').getAttribute('aria-expanded'),'false');
      await phone.mouse.move(80,272);await phone.mouse.down();await phone.mouse.move(219,380,{steps:14});await phone.mouse.up();
      await button(phone,'撤销').tap();await button(phone,'重做').tap();
      const scale=await paper.evaluate(async c=>{
        const capture=c.setPointerCapture;
        c.setPointerCapture=()=>{};
        const fire=(type,id,x)=>c.dispatchEvent(new PointerEvent('pointer'+type,{bubbles:true,
          pointerId:id,pointerType:'touch',button:0,buttons:type==='up'?0:1,clientX:x,clientY:290}));
        fire('down',10,100);fire('down',11,240);
        for(let n=1;n<=6;n++){
          fire('move',10,100-n*5);fire('move',11,240+n*5);
          await new Promise(requestAnimationFrame);
        }
        fire('up',10,70);fire('up',11,270);
        c.setPointerCapture=capture;
        await new Promise(resolve=>setTimeout(resolve,320));
        await window.paperSettled();
        return new DOMMatrix(document.querySelector('.document-layer').style.transform).a;
      });
      assert(scale>1.2);
      await button(phone,'文档').tap();
      await phone.getByRole('menu').waitFor();
      await phone.keyboard.press('Escape');
      await phone.locator('.glass-menu').waitFor({state:'detached'});
      assert(await button(phone,'文档').evaluate(el=>el===document.activeElement));
      await button(phone,'搜索 · 询问画布助教').tap();
      await phone.locator('.assistant-frame[data-stage=ready]').waitFor();
      await plain(phone);await shot(phone,'assistant');
      const chat=await phone.locator('.assistant-frame').boundingBox();
      assert(chat.x+chat.width<=(await phone.locator('aside').boundingBox()).x);
      assert(chat.y+chat.height<=(await phone.locator('.frame-readout').boundingBox()).y);
      await phone.locator('.assistant-frame textarea').tap();
      await button(phone,'关闭画布助教').tap();
      await phone.locator('.assistant-frame').waitFor({state:'hidden'});
      await phone.getByLabel('导入本机文件',{exact:true}).setInputFiles({name:'practice.pdf',mimeType:'application/pdf',buffer:bytes});
      await phone.getByRole('alertdialog').waitFor();
      await shot(phone,'import');
      await button(phone,'添加到当前画板').tap();await button(phone,'确认放置').tap();
      await phone.locator('.document-page > canvas').first().waitFor();
      await phone.locator('.page-badge').waitFor();
      await phone.getByRole('combobox').tap();
      await phone.getByRole('option',{name:'+新画板',exact:true}).waitFor();
      await phone.keyboard.press('Escape');
      await phone.waitForTimeout(450);
      assert.deepEqual(await size(),original);
      await plain(phone);
      await settings(phone);await shot(phone,'phone');
      await phone.locator('.render-settings').getByText(/液态玻璃已关闭/).first().waitFor();
      const reports=await phone.evaluate(()=>Object.values(JSON.parse(localStorage.getItem('miles-write-render-report-v1')).local));
      assert(reports.length && reports.every(g=>g.powerSaving && g.glass==='off' && g.controls==='off' && g.atlas==='off'));
      await plain(phone);
      await change(phone,false);
      await reopenBoard(phone);
      await phone.locator('.tools[data-glass-ready]').waitFor();
      await button(phone,'铅笔').tap();
      assert.equal(Number(await slider.inputValue()),value);
      assert.equal(await finger.getAttribute('aria-checked'),'true');
      await phone.locator('.glass-slider.ready canvas').waitFor({state:'attached'});
      await phone.keyboard.press('Escape');
      await settings(phone);await change(phone,true);
      await reopenBoard(phone);
      await phone.locator('.document-page > canvas').first().waitFor();
      await plain(phone);
      await phone.close();
      const ipad=await browser.newPage({viewport:{width:1024,height:768},locale:'zh-CN',hasTouch:true,deviceScaleFactor:2,serviceWorkers:'block',
        userAgent:'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15) AppleWebKit/605.1.15 Version/26.0 Safari/605.1.15'});
      ipad.on('pageerror',e=>errors.push(e.message));
      await ipad.addInitScript(()=>Object.defineProperty(navigator,'maxTouchPoints',{value:5}));
      await enterRenderFixture(ipad,url);
      await ipad.locator('.tools[data-glass-ready]').waitFor();
      await settings(ipad);await change(ipad,true);
      await shot(ipad,'ipad');
      await reopenBoard(ipad);
      assert.equal(await ipad.locator('[data-glass-host],.glass-surface,.live-lenses').count(),0);
      await shot(ipad,'board');
      assert.deepEqual(errors,[]);
      console.log(name,mode,'phone default, no glass work, native controls, ink, PDF, persistence, full restoration and iPad opt-in passed');
    }finally{await browser.close();}
  }
}finally{await server?.close();}
