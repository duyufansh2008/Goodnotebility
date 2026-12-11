import assert from 'node:assert/strict';
import { chromium, webkit } from 'playwright';
import { preview, enter } from './accounts.mjs';
import { PDFDocument } from 'pdf-lib';

const pdf=await PDFDocument.create();
pdf.addPage([200,130]);pdf.addPage([170,110]);
const bytes=Buffer.from(await pdf.save());
const server=process.env.WRITE_URL?null:await preview({preview:{host:'127.0.0.1',port:0}});
const url=process.env.WRITE_URL || 'http://127.0.0.1:'+server.httpServer.address().port+'/write/';
try{
  for(const name of (process.env.WRITE_ENGINES || 'chromium,webkit').split(',')){
    const browser=await ({chromium,webkit})[name].launch(name==='webkit' && process.env.WRITE_WEBKIT?{executablePath:process.env.WRITE_WEBKIT}:{});
    try{
      const ctx=await browser.newContext({viewport:{width:390,height:720},hasTouch:true});
      const page=await ctx.newPage();page.setDefaultTimeout(20000);
      const errors=[];page.on('pageerror',e=>errors.push(e.message));
      const btn=name=>page.getByRole('button',{name,exact:true});
      const pick=filename=>page.getByLabel('导入本机文件',{exact:true}).setInputFiles({name:filename,mimeType:'application/pdf',buffer:bytes});
      const doc=name=>page.locator('img[alt="'+name+' · 1"]');
      const select=page.getByRole('combobox');
      await enter(page,url);await page.locator('.paper.ready').waitFor();
      const frames=await select.evaluate(async trigger=>{
        trigger.click();
        const widths=[];
        for(let i=0;i<14;i++){
          await new Promise(requestAnimationFrame);
          const popup=document.querySelector('[role=listbox]')?.closest('[data-glass-popup]');
          if(popup && Number(getComputedStyle(popup).opacity)>.9){
            widths.push([popup.getBoundingClientRect().width,trigger.getBoundingClientRect().width]);
          }
        }
        return widths;
      });
      assert(frames.length,'The board menu became visible');
      assert(frames.every(([menu,trigger])=>Math.abs(menu-trigger)<1),JSON.stringify(frames));
      await page.keyboard.press('Escape');
      const shot=async label=>{if(process.env.WRITE_SHOTS){await page.waitForTimeout(650);await page.screenshot({path:process.env.WRITE_SHOTS+'-'+name+'-'+label+'.png'});}};
      async function switchBoard(id){
        await select.click();
        await page.getByRole('option',{name:'画板 '+id,exact:true}).click();
        await page.waitForFunction(id=>document.querySelector('[role=combobox]')?.textContent?.includes('画板 '+id),id);
        await page.locator('.paper.ready').waitFor();
      }
      assert.match(await select.innerText(),/画板 1/);
      await pick('讲义.pdf');await page.getByRole('alertdialog').waitFor();
      assert.equal(await doc('讲义.pdf').count(),0);
      await shot('choose');await btn('添加到当前画板').click();
      const frame=page.locator('.placement-page').first();
      await frame.waitFor();await shot('preview');
      const first=await frame.boundingBox();
      const next=await page.locator('.placement-page').nth(1).boundingBox();
      assert.equal(await doc('讲义.pdf').count(),0);
      await page.mouse.move(first.x+40,first.y+40);await page.mouse.down();
      await page.mouse.move(first.x+65,first.y+56,{steps:4});await page.mouse.up();
      await frame.focus();await frame.press('ArrowRight');
      const moved=await frame.boundingBox();
      assert.equal(Math.round(moved.x-first.x),26);assert.equal(Math.round(moved.y-first.y),16);
      assert.equal(Math.round((await page.locator('.placement-page').nth(1).boundingBox()).x-next.x),26);
      await page.evaluate(()=>{
        document.querySelector('.place-confirm').addEventListener('click',()=>{
          requestAnimationFrame(()=>{
            window.emptyAtReveal=!!document.querySelector('.placement-page')?.getAnimations().length &&
              !document.querySelector('img[alt="讲义.pdf · 1"]');
          });
        },{once:true});
      });
      await btn('确认放置').click();await doc('讲义.pdf').waitFor();
      assert.equal(await page.evaluate(()=>window.emptyAtReveal),true);
      const result=await doc('讲义.pdf').boundingBox();assert.equal(Math.round(result.x),Math.round(moved.x));assert.equal(Math.round(result.y),Math.round(moved.y));
      await btn('撤销').click();await doc('讲义.pdf').waitFor({state:'hidden'});
      await btn('重做').click();await doc('讲义.pdf').waitFor();
      const view=await page.locator('main').getAttribute('style');
      await pick('取消.pdf');await btn('取消').click();
      assert.equal(await doc('取消.pdf').count(),0);
      await pick('取消.pdf');await btn('添加到当前画板').click();await frame.waitFor();await page.keyboard.press('Escape');
      await frame.waitFor({state:'hidden'});assert.equal(await page.locator('main').getAttribute('style'),view);
      await pick('独立.pdf');await btn('新建画板').click();await doc('独立.pdf').waitFor();
      assert.match(await select.innerText(),/画板 2/);assert.equal(await doc('讲义.pdf').count(),0);
      await page.reload();await doc('独立.pdf').waitFor();assert.match(await select.innerText(),/画板 2/);
      await select.click();await page.getByRole('option',{name:'画板 1',exact:true}).waitFor();
      await page.waitForFunction(()=>[...document.querySelectorAll('[role=option]')].every(el=>Number(getComputedStyle(el).opacity)>.96));
      await shot('select');
      await page.keyboard.press('Escape');
      await switchBoard(1);await doc('讲义.pdf').waitFor();assert.equal(await doc('独立.pdf').count(),0);
      await page.emulateMedia({reducedMotion:'reduce'});await pick('低动态.pdf');await btn('添加到当前画板').click();
      assert.equal(await doc('低动态.pdf').count(),0);await btn('确认放置').click();await doc('低动态.pdf').waitFor();
      await switchBoard(2);await doc('独立.pdf').waitFor();
      const other=await ctx.newPage();await other.goto(url);await other.locator('.paper.ready').waitFor();
      await Promise.all([page,other].map(async (tab,i)=>{
        const filename='并行'+i+'.pdf';
        await tab.getByLabel('导入本机文件',{exact:true}).setInputFiles({name:filename,mimeType:'application/pdf',buffer:bytes});
        await tab.getByRole('button',{name:'新建画板'}).click();
        await tab.locator('img[alt="'+filename+' · 1"]').waitFor();
      }));
      const assigned=await Promise.all([page,other].map(tab=>tab.getByRole('combobox').innerText()));
      assert.deepEqual(assigned.sort(),['画板 3','画板 4']);
      await other.close();
      await select.click();await page.getByRole('option',{name:'更新日志',exact:true}).click();
      await page.getByRole('main',{name:'更新日志',exact:true}).waitFor();
      await select.click();await page.getByRole('option',{name:'+新画板',exact:true}).click();
      await page.waitForFunction(()=>document.querySelector('[role=combobox]')?.textContent==='画板 5');
      await page.locator('.paper.ready').waitFor();
      assert.equal(await page.locator('.document-page').count(),0);assert.ok(await btn('撤销').isDisabled());
      await page.reload();await page.locator('.paper.ready').waitFor();assert.equal(await select.innerText(),'画板 5');
      await switchBoard(2);await doc('独立.pdf').waitFor();
      await select.click();await page.getByRole('option',{name:'+新画板',exact:true}).click();
      await page.waitForFunction(()=>document.querySelector('[role=combobox]')?.textContent==='画板 6');
      assert.deepEqual(errors,[]);
      console.log(name+' verified destination, page group drag, cancel, first reveal frame, undo, board isolation, reload and reduced motion');
    }finally{await browser.close();}
  }
}finally{await server?.close();}
