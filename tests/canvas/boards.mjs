import assert from 'node:assert/strict';
import { chromium, webkit } from 'playwright';
import { preview, enter } from '../fixtures/accounts.mjs';
import { PDFDocument } from 'pdf-lib';

const pdf=await PDFDocument.create();
pdf.addPage([200,130]);pdf.addPage([170,110]);
const bytes=Buffer.from(await pdf.save());
const server=process.env.WRITE_URL?null:await preview({preview:{host:'127.0.0.1',port:0}});
const url=process.env.WRITE_URL || 'http://127.0.0.1:'+server.httpServer.address().port+'/write/';

// Read the glass itself before input and throughout the animation. A worker bitmap
// can lag the DOM shadow for several paints even when the menu is perfectly aligned.
async function checkMenuGlass(page){
  const button=page.getByRole('combobox');
  await button.locator(':scope[data-glass-ready]').waitFor();
  await page.evaluate(()=>{
    const probe=document.createElement('canvas');probe.width=probe.height=1;
    const ctx=probe.getContext('2d',{willReadFrequently:true});
    const trigger=document.querySelector('.board-select button');
    const trace={frames:0,opening:0,closing:0,blank:[]};
    function alpha(canvas,x,y){
      const r=canvas.getBoundingClientRect();
      ctx.clearRect(0,0,1,1);
      ctx.drawImage(canvas,Math.floor((x-r.x)*canvas.width/r.width),Math.floor((y-r.y)*canvas.height/r.height),1,1,0,0,1,1);
      return ctx.getImageData(0,0,1,1).data[3];
    }
    function sample(){
      const a=trigger.getBoundingClientRect(),x=a.x+a.width/2;
      if(alpha(trigger.querySelector('canvas'),x,a.y+a.height/2)<32)trace.blank.push(['trigger',trace.frames]);
      const popup=document.querySelector('[data-glass-popup]');
      const shadow=popup?.querySelector('[data-glass-card-shadow]');
      if(shadow && getComputedStyle(popup).visibility==='visible'){
        const r=shadow.getBoundingClientRect(),top=Math.max(a.bottom+2,r.top+2);
        if(Number(shadow.style.opacity)>.15 && r.bottom-top>6){
          trace[popup.hasAttribute('data-open')?'opening':'closing']++;
          if(alpha(popup.querySelector('canvas'),r.x+r.width/2,(top+r.bottom)/2)<32)trace.blank.push(['surface',trace.frames]);
        }
      }
      trace.frames++;
      window.menuGlassRAF=requestAnimationFrame(sample);
    }
    window.menuGlass=trace;sample();
  });
  await button.tap();
  await page.waitForFunction(()=>window.menuGlass.opening>=3);
  // Reverse a closing gesture before its panel has unmounted.
  const box=await button.boundingBox(),x=box.x+box.width/2,y=box.y+box.height/2;
  await page.touchscreen.tap(x,y);
  await page.waitForFunction(()=>window.menuGlass.closing>0);
  await page.touchscreen.tap(x,y);
  await page.waitForFunction(()=>document.querySelector('[data-glass-popup][data-open]') &&
    [...document.querySelectorAll('[role=option]')].every(el=>Number(getComputedStyle(el).opacity)>.99));
  await page.touchscreen.tap(x,y);
  await page.getByRole('listbox').waitFor({state:'hidden'});
  const result=await page.evaluate(()=>{cancelAnimationFrame(window.menuGlassRAF);return window.menuGlass;});
  assert.deepEqual(result.blank,[],JSON.stringify(result));
}

async function checkMenuOpening(page, open, motion=true){
  await page.evaluate(()=>{
    window.boardMenuFrames=new Promise(resolve=>{
      const frames=[];
      const deadline=performance.now()+60000;
      function read(){
        const trigger=document.querySelector('.board-controls [role=combobox]');
        const popup=document.querySelector('[data-slot="select-content"][data-glass-popup][data-open]');
        if(popup){
          const anchor=document.querySelector('.board-select').getBoundingClientRect();
          const b=popup.getBoundingClientRect();
          const style=getComputedStyle(popup);
          const canvas=popup.querySelector('canvas');
          const fallback=popup.hasAttribute('data-glass-off');
          if(b.width && b.height && popup.dataset.side && (fallback || canvas.getBoundingClientRect().width>0)){
            frames.push({
              left:b.left-anchor.left,right:b.right-anchor.right,
              bottom:b.bottom,viewport:window.visualViewport.height+window.visualViewport.offsetTop,
              visible:style.visibility==='visible' && Number(style.opacity)===1,
              unclipped:getComputedStyle(trigger).overflow==='visible',
              joined:!!canvas.style.clipPath,
              settled:[...popup.querySelectorAll('[role=listbox],[role=option]')].every(el=>Number(getComputedStyle(el).opacity)>.99)
            });
          }
        }
        if(frames.at(-1)?.settled || performance.now()>deadline)resolve(frames);
        else requestAnimationFrame(read);
      }
      requestAnimationFrame(read);
    });
  });
  await open();
  const frames=await page.evaluate(()=>window.boardMenuFrames);
  assert(frames.at(-1)?.settled,'The glass and its options finished opening');
  for(const frame of frames){
    assert(Math.abs(frame.left)<1 && Math.abs(frame.right)<1,JSON.stringify(frame));
    assert(frame.visible && frame.unclipped && frame.bottom<=frame.viewport+1,JSON.stringify(frame));
  }
  if(motion)assert(frames.some(frame=>frame.joined && !frame.settled),'The glass stretched before its options appeared '+JSON.stringify(frames.slice(0,2)));
  await page.keyboard.press('Escape');
  await page.locator('[data-slot="select-content"][data-glass-popup]').waitFor({state:'hidden'});
}

try{
  for(const name of (process.env.WRITE_ENGINES || 'chromium,webkit').split(',')){
    const browser=await ({chromium,webkit})[name].launch(name==='chromium'?
      {args:['--enable-unsafe-webgpu','--enable-unsafe-swiftshader','--use-angle=swiftshader','--enable-features=Vulkan','--use-vulkan=swiftshader']}:
      process.env.WRITE_WEBKIT?{executablePath:process.env.WRITE_WEBKIT}:{});
    try{
      const ctx=await browser.newContext({locale:'zh-CN',viewport:{width:390,height:720},hasTouch:true});
      const page=await ctx.newPage();page.setDefaultTimeout(20000);
      const errors=[];page.on('pageerror',e=>errors.push(e.message));
      const btn=name=>page.getByRole('button',{name,exact:true});
      const pick=filename=>page.getByLabel('导入本机文件',{exact:true}).setInputFiles({name:filename,mimeType:'application/pdf',buffer:bytes});
      const doc=name=>page.getByRole('img',{name:name+' · 1',exact:true});
      const select=page.getByRole('combobox');
      await enter(page,url);await page.locator('.paper.ready').waitFor();
      await checkMenuGlass(page);
      await checkMenuOpening(page,()=>select.tap());
      const shot=async label=>{if(process.env.WRITE_SHOTS){await page.waitForTimeout(650);await page.screenshot({path:process.env.WRITE_SHOTS+'-'+name+'-'+label+'.png'});}};
      async function switchBoard(id){
        await select.click();
        // The 2.6s local naming timer can fire while the menu is opening on slower devices.
        const expected=id===2?/^(画板 2|独立\.pdf)$/:/^(画板 1|讲义\.pdf)$/;
        await page.getByRole('option',{name:expected}).click();
        await select.getByText(expected).first().waitFor();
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
              !document.querySelector('.document-page[aria-label="讲义.pdf · 1"]');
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
      await pick('独立.pdf');await btn('新建画板').click();await btn('确认放置').click();await doc('独立.pdf').waitFor();
      assert.match(await select.innerText(),/^(画板 2|独立\.pdf)$/);assert.equal(await doc('讲义.pdf').count(),0);
      await page.reload();await doc('独立.pdf').waitFor();assert.match(await select.innerText(),/^(画板 2|独立\.pdf)$/);
      await select.click();await page.getByRole('option',{name:/^(画板 1|讲义\.pdf)$/}).waitFor();
      await page.waitForFunction(()=>[...document.querySelectorAll('[role=option]')].every(el=>Number(getComputedStyle(el).opacity)>.96));
      await shot('select');
      await page.keyboard.press('Escape');
      await switchBoard(1);await doc('讲义.pdf').waitFor();assert.equal(await doc('独立.pdf').count(),0);
      await page.emulateMedia({reducedMotion:'reduce'});await pick('低动态.pdf');await btn('添加到当前画板').click();
      assert.equal(await doc('低动态.pdf').count(),0);await btn('确认放置').click();await doc('低动态.pdf').waitFor();
      await switchBoard(2);await doc('独立.pdf').waitFor();
      const other=await ctx.newPage();await other.goto(url+'open.html');await other.locator('.library [data-board]').first().click();await other.locator('.paper.ready').waitFor();
      await Promise.all([page,other].map(async (tab,i)=>{
        const filename='并行'+i+'.pdf';
        await tab.getByLabel('导入本机文件',{exact:true}).setInputFiles({name:filename,mimeType:'application/pdf',buffer:bytes});
        await tab.getByRole('button',{name:'新建画板'}).click();
        await tab.getByRole('button',{name:'确认放置'}).click();
        await tab.getByRole('img',{name:filename+' · 1',exact:true}).waitFor();
      }));
      // Distinct board identities must survive concurrent creation and automatic naming.
      const assigned=await Promise.all([page,other].map(tab=>tab.evaluate(()=>history.state.board)));
      assert.deepEqual(assigned.sort(),[3,4]);
      await other.close();
      await select.click();await page.getByRole('option',{name:'设置',exact:true}).click();
      await page.getByRole('button',{name:'查看更新日志',exact:true}).click();
      await page.getByRole('main',{name:'更新日志',exact:true}).waitFor();
      await select.click();await page.getByRole('option',{name:'+新画板',exact:true}).click();
      await page.waitForFunction(()=>document.querySelector('[role=combobox]')?.textContent==='画板 5');
      await page.locator('.paper.ready').waitFor();
      assert.equal(await page.locator('.document-page').count(),0);assert.ok(await btn('撤销').isDisabled());
      await page.reload();await page.locator('.paper.ready').waitFor();assert.equal(await select.innerText(),'画板 5');
      await switchBoard(2);await doc('独立.pdf').waitFor();
      await select.click();await page.getByRole('option',{name:'+新画板',exact:true}).click();
      await page.waitForFunction(()=>document.querySelector('[role=combobox]')?.textContent==='画板 6');
      const title='香港中學文憑試會計卷 2A 練習及課堂筆記';
      await page.evaluate(title=>new Promise((resolve,reject)=>{
        const req=indexedDB.open(window.personalDatabase());
        req.onerror=()=>reject(req.error);
        req.onsuccess=()=>{
          const db=req.result;
          const tx=db.transaction('boards','readwrite');
          const store=tx.objectStore('boards');
          for(const [id,text] of [[6,title],[2,'附件和手寫筆記'.repeat(12)]]){const q=store.get(id);q.onsuccess=()=>store.put({...q.result,title:text},id);}
          tx.oncomplete=()=>{db.close();resolve();};
          tx.onabort=()=>{db.close();reject(tx.error);};
        };
      }),title);
      await page.reload();await select.getByText(title,{exact:true}).waitFor();
      await page.emulateMedia({reducedMotion:'no-preference'});
      for(const viewport of [{width:1024,height:768},{width:390,height:720},{width:844,height:320}]){
        await page.setViewportSize(viewport);
        await checkMenuOpening(page,()=>select.tap());
      }
      await page.emulateMedia({reducedMotion:'reduce'});
      await checkMenuOpening(page,()=>select.press('Space'),false);
      assert.equal(await select.evaluate(el=>document.activeElement===el),true);
      assert.deepEqual(errors,[]);
      console.log(name+' verified board menu alignment and labels from the first visible frame, placement, undo, board isolation and reload');
    }finally{await browser.close();}
  }
}finally{await server?.close();}
