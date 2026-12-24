import assert from 'node:assert/strict';
import { chromium, webkit } from 'playwright';
import { fixtureSession, installPaperReader, preview } from '../fixtures/accounts.mjs';

const server=await preview({preview:{host:'127.0.0.1',port:0}});
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/';
const context={locale:'en-US',viewport:{width:390,height:740},serviceWorkers:'block'};
const titles=['Make your first mark','Move around the board','Mark up a document','Ask as you write','Organize your boards'];

try {
  for(const engine of (process.env.WRITE_ENGINES || 'chromium,webkit').split(',')){
    const browser=await ({chromium,webkit})[engine].launch(engine==='webkit'?{executablePath:process.env.WRITE_WEBKIT}:{});
    try{
      const page=await browser.newPage(context);
      await installPaperReader(page);
      const errors=[];page.on('pageerror',error=>errors.push(error.message));
      await fixtureSession(page,url,'first-user',{tutorial:true});
      await page.goto(url);
      await page.getByRole('heading',{name:'Goodnotebility',exact:true}).waitFor();
      assert.equal(await page.getByRole('heading',{name:'Getting started'}).count(),0);
      // Check the first rendered frame, including the ink canvas and the active lesson.
      await page.addInitScript(()=>{
        window.tutorialFirstFrame=new Promise(resolve=>{
          const observer=new MutationObserver(()=>{
            if(!document.querySelector('.tutorial-ink'))return;
            observer.disconnect();
            requestAnimationFrame(()=>{
              const canvas=document.querySelector('.tutorial-ink');
              const ink=canvas.getContext('2d').getImageData(0,0,canvas.width,canvas.height).data;
              resolve({blank:!ink.some(value=>value),title:document.querySelector('.tutorial-copy h2')?.textContent});
            });
          });
          observer.observe(document,{subtree:true,childList:true});
        });
      });
      await page.goto(url+'open.html');await page.locator('.library [data-board]').first().click();
      const heading=page.getByRole('heading',{name:'Getting started',exact:true});
      await heading.waitFor();
      await page.waitForFunction(()=>document.activeElement?.textContent==='Getting started');
      assert.deepEqual(await page.evaluate(()=>window.tutorialFirstFrame),{blank:true,title:titles[0]});
      assert.equal(await page.locator('canvas.paper').count(),0);
      await page.waitForFunction(()=>{
        const canvas=document.querySelector('.tutorial-ink');
        return canvas.getContext('2d').getImageData(0,0,canvas.width,canvas.height).data.some(value=>value);
      });
      const firstInk=await page.locator('.tutorial-ink').elementHandle();
      await page.getByRole('button',{name:'Replay animation',exact:true}).click();
      assert.equal(await firstInk.evaluate(el=>el.isConnected),false);
      await firstInk.dispose();
      for(let i=1;i<titles.length;i++){
        await page.getByRole('button',{name:'Next',exact:true}).click();
        await page.getByRole('heading',{name:titles[i],exact:true}).waitFor();
        assert.equal(await page.locator('.tutorial-screen').evaluate(el=>el.scrollWidth>el.clientWidth+2),false);
      }
      await page.getByRole('button',{name:'Previous',exact:true}).click();
      await page.getByRole('heading',{name:titles[3],exact:true}).waitFor();
      await page.getByRole('button',{name:'Next',exact:true}).click();
      await page.getByRole('button',{name:'Finish tutorial',exact:true}).click();
      await page.locator('canvas.paper.ready').waitFor();
      assert.equal(await page.getByRole('button',{name:'Undo',exact:true}).isDisabled(),true);
      await page.reload();
      await page.locator('canvas.paper.ready').waitFor();
      assert.equal(await heading.count(),0);

      await page.getByRole('button',{name:'Settings',exact:true}).click();
      const replay=page.getByRole('button',{name:'Watch tutorial again',exact:true});
      await replay.click();
      await page.getByRole('heading',{name:titles[0],exact:true}).waitFor();
      assert.equal(await page.getByRole('button',{name:'Back to board',exact:true}).count(),0);
      await page.keyboard.press('Escape');
      await replay.waitFor();
      await page.waitForFunction(()=>document.activeElement?.textContent==='Watch tutorial again');
      assert.ok(await replay.evaluate(button=>button===document.activeElement));
      // Enter should reopen the tutorial without another tap or Tab traversal.
      await page.keyboard.press('Enter');
      await page.getByRole('heading',{name:titles[0],exact:true}).waitFor();
      await page.keyboard.press('Escape');
      await replay.waitFor();
      await page.waitForFunction(()=>document.activeElement?.textContent==='Watch tutorial again');
      assert.ok(await replay.evaluate(button=>button===document.activeElement));

      await fixtureSession(page,url,'second-user',{tutorial:true});
      await page.emulateMedia({reducedMotion:'reduce'});
      await page.goto(url+'open.html');await page.locator('.library [data-board]').first().click();
      await heading.waitFor();
      await page.locator('.tutorial-ink').waitFor();
      const reduced=await page.locator('.tutorial-ink').evaluate(canvas=>({
        animation:getComputedStyle(canvas.closest('.tutorial-paper')).animationName,
        pixels:canvas.getContext('2d').getImageData(0,0,canvas.width,canvas.height).data.some(value=>value),
      }));
      assert.deepEqual(reduced,{animation:'none',pixels:true});
      await page.getByRole('button',{name:'Skip tutorial',exact:true}).click();
      await page.locator('canvas.paper.ready').waitFor();
      await page.reload();
      await page.locator('canvas.paper.ready').waitFor();
      assert.equal(await heading.count(),0);
      assert.deepEqual(errors,[]);
      console.log(engine,'first frame, five lessons, animation replay, persistent finish/skip, account separation and reduced motion passed');
    }finally{await browser.close();}
  }
}finally{await server.close();}
