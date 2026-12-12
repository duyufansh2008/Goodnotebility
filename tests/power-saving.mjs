import assert from 'node:assert/strict';
import {PDFDocument} from 'pdf-lib';
import {chromium,webkit} from 'playwright';
import {enterRenderFixture,preview} from './accounts.mjs';
import {settingsKey} from '../src/render/preferences.mjs';

const server=process.env.WRITE_URL?null:await preview({preview:{host:'127.0.0.1',port:0}});
const url=process.env.WRITE_URL||'http://127.0.0.1:'+server.httpServer.address().port+'/write/';
const pdf=await PDFDocument.create();
pdf.addPage([450,550]).drawText('Low Power Mode fixture',{x:35,y:490});
const file=Buffer.from(await pdf.save());
try{
  for(const name of (process.env.WRITE_ENGINES||'chromium,webkit').split(',')){
    const browser=await ({chromium,webkit})[name].launch({
      executablePath:name==='webkit'?process.env.WRITE_WEBKIT:process.env.WRITE_CHROMIUM,
      ...(name==='chromium'?{args:['--enable-unsafe-swiftshader']}:{}),
    });
    try{
      for(const mode of process.env.WRITE_NAV_MODE ? [process.env.WRITE_NAV_MODE] : ['current','previous']){
        const page=await browser.newPage({locale:'zh-CN',viewport:{width:1024,height:768},hasTouch:true,deviceScaleFactor:2,serviceWorkers:'block'});
        try{
          const errors=[];
          page.on('pageerror',e=>errors.push(e.message));
          // Catch initialization, not just optical canvases left in the DOM.
          await page.addInitScript(({key,mode})=>{
            if(!localStorage.getItem(key))localStorage.setItem(key,JSON.stringify({mode:mode==='previous'?'previous':'auto'}));
            Object.defineProperty(navigator,'maxTouchPoints',{value:5});
            Object.defineProperty(navigator,'userAgent',{value:'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15) AppleWebKit/605.1.15 Version/26.0 Safari/605.1.15'});
            window.glassContexts=[];
            for(const type of [HTMLCanvasElement,globalThis.OffscreenCanvas].filter(Boolean)){
              const getContext=type.prototype.getContext;
              type.prototype.getContext=function(kind,...args){
                if(/^webgl/.test(kind))window.glassContexts.push(kind);
                return getContext.call(this,kind,...args);
              };
            }
          },{key:settingsKey,mode});
          await enterRenderFixture(page,url);
          const button=label=>page.getByRole('button',{name:label,exact:true});
          const paper=page.locator('canvas.paper.ready');
          const toggle=page.getByRole('switch',{name:'省电模式'});
          const plain=page.locator('html[data-plain-controls]');
          const glass=page.locator('canvas.glass-surface,canvas.live-lenses,canvas[data-glass-gather],canvas[data-sweep-band],.glass-slider canvas');
          const paperProfile=()=>paper.evaluate(c=>[c.dataset.renderer,c.width,c.height]);
          assert.equal(await page.locator('html').getAttribute('data-render-variant'),mode);
          await page.waitForFunction(()=>document.querySelector('.tools[data-glass-ready] > canvas')?.width>1);
          await page.evaluate(()=>window.paperSettled());
          const reference=await paperProfile();
          async function settings(){
            await button('设置').click();
            await button('性能').click();
            await toggle.waitFor();
          }
          async function setPower(enabled){
            await Promise.all([page.waitForEvent('load'),toggle.click()]);
            await plain.waitFor({state:enabled?'attached':'detached'});
            assert.equal(await toggle.isChecked(),enabled);
            assert.equal(await page.evaluate(key=>JSON.parse(localStorage.getItem(key)).powerSaving,settingsKey),enabled);
          }
          await settings();
          await setPower(true);
          assert(await page.getByLabel('选择渲染模式').evaluate(el=>el instanceof HTMLSelectElement));
          await button('返回画板').click();
          await paper.waitFor();
          await page.evaluate(()=>window.paperSettled());
          await page.waitForFunction(([renderer,width,height])=>{
            const canvas=document.querySelector('canvas.paper.ready');
            return canvas?.dataset.renderer===renderer && canvas.width===width && canvas.height===height;
          },reference);
          assert.deepEqual(await paperProfile(),reference);
          const boardSelect=page.getByLabel('切换画板');
          assert(await boardSelect.evaluate(el=>el instanceof HTMLSelectElement));
          await boardSelect.selectOption('0');
          await button('返回画板').click();
          await paper.waitFor();
          const style=await page.locator('.tools').evaluate(el=>{
            const css=getComputedStyle(el);
            return {background:css.backgroundColor,filter:css.backdropFilter||css.webkitBackdropFilter};
          });
          assert.equal(style.filter,'none');
          assert.equal(style.background,'rgb(255, 255, 255)');
          await button('铅笔').click();
          const slider=page.getByRole('slider',{name:'铅笔粗细'});
          await slider.waitFor();
          const width=await slider.inputValue();
          await slider.press('ArrowRight');
          await slider.press('Enter');
          await button('铅笔').click();
          assert.notEqual(await slider.inputValue(),width);
          const touch=page.getByRole('switch',{name:'手指书写'});
          await touch.click();
          assert(await touch.isChecked());
          await touch.click();
          await button('文档').click();
          await page.getByRole('menuitem',{name:'导入本机文件'}).waitFor();
          await page.keyboard.press('Escape');
          await page.getByRole('menu',{name:'文档'}).waitFor({state:'detached'});
          await page.getByLabel('导入本机文件',{exact:true}).setInputFiles({name:'Power.pdf',mimeType:'application/pdf',buffer:file});
          await button('添加到当前画板').click();
          await button('确认放置').click();
          await page.locator('.document-page').first().waitFor();
          await page.mouse.move(300,240);
          await page.mouse.down();
          await page.mouse.move(340,271,{steps:8});
          await page.mouse.up();
          await button('撤销').click();
          await button('重做').click();
          await paper.evaluate(async c=>{
            const frame=()=>new Promise(requestAnimationFrame);
            c.setPointerCapture=()=>{};
            const send=(type,id,x,y)=>c.dispatchEvent(new PointerEvent('pointer'+type,{
              bubbles:true,pointerType:'touch',pointerId:id,button:0,buttons:type==='up'?0:1,clientX:x,clientY:y,
            }));
            send('down',1,260,310);send('down',2,400,310);
            for(let i=1;i<=5;i++){send('move',1,260-i*8,310);send('move',2,400+i*8,310);await frame();}
            send('up',1,220,310);send('up',2,440,310);
          });
          await page.locator('main[data-navigating]').waitFor({state:'detached'});
          await button('搜索 · 询问画布助教').click();
          await page.locator('.assistant-frame').waitFor();
          await button('文档').click();
          const download=page.waitForEvent('download');
          await page.getByRole('menuitem',{name:'导出批注 PDF'}).click();
          assert.match((await download).suggestedFilename(),/\.pdf$/);
          assert.equal(await glass.count(),0);
          assert.deepEqual(await page.evaluate(()=>window.glassContexts),[]);
          await settings();
          await setPower(false);
          await button('返回画板').click();
          await page.waitForFunction(()=>document.querySelector('.tools[data-glass-ready] > canvas')?.width>1);
          await page.locator('.document-page').first().waitFor();
          assert.equal(await page.locator('html').getAttribute('data-render-variant'),mode);
          assert.deepEqual(errors,[]);
          console.log(name,mode,'glass off, input and PDF normal, glass restored');
        }finally{await page.close();}
      }
    }finally{await browser.close();}
  }
}finally{await server?.close();}
