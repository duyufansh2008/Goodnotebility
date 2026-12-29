import assert from 'node:assert/strict';
import {pathToFileURL} from 'node:url';
import {chromium,webkit} from 'playwright';
import {enter,fixtureSession,installPaperReader,preview} from '../fixtures/accounts.mjs';

// A separate origin and in-memory account store for each home run. Each
// browser.newPage creates its own context with a fresh storage partition.
export async function checkHome(name,browser,live){
  const started=performance.now();
  const server=live?undefined:await preview({preview:{host:'127.0.0.1',port:0}});
  const url=live || 'http://127.0.0.1:'+server.httpServer.address().port+'/write/';
  try{
    const page=await browser.newPage({locale:'zh-CN',viewport:{width:390,height:744},hasTouch:name==='chromium',reducedMotion:'reduce',serviceWorkers:'block'});
    await installPaperReader(page);
    const errors=[];
    page.on('pageerror',error=>errors.push(error.message));
    assert.equal((await page.goto(url+'index.html')).status(),200);
    await page.getByRole('heading',{name:'Goodnotebility',exact:true}).waitFor();
    await page.getByRole('button',{name:'使用 Google 账户登录'}).waitFor();
    const board=page.locator('canvas.paper.ready');
    await board.waitFor();
    await page.getByRole('link',{name:'试写一笔'}).click();
    await page.waitForFunction(()=>document.activeElement?.id==='try-write');
    assert.equal(await page.locator('.home-paper-reveal').evaluate(el=>getComputedStyle(el).display),'none');
    await page.evaluate(()=>window.paperSettled());
    const point={x:22,y:125};
    const sample=()=>board.evaluate(async(paper,{x,y})=>{
      await window.paperSettled();
      const k=paper.width/paper.clientWidth;
      return window.paperPixels(paper).getImageData(Math.round(x*k),Math.round(y*k),1,1).data[3];
    },point);
    const before=await sample();
    const box=await board.boundingBox();
    await page.mouse.move(box.x+point.x,box.y+point.y-8);
    await page.mouse.down();
    await page.mouse.move(box.x+point.x,box.y+point.y+10,{steps:9});
    await page.mouse.up();
    const undo=page.getByRole('button',{name:'撤销'});
    assert.equal(await undo.isEnabled(),true);
    assert.ok(await sample()>before,'Ink should appear under the pointer after the page scrolls');
    await undo.click();
    assert.equal(await sample(),before);
    await page.getByRole('button',{name:'重做'}).click();
    assert.ok(await sample()>before);
    if(name==='chromium'){
      await undo.click();
      const cdp=await page.context().newCDPSession(page);
      const finger=(type,y)=>cdp.send('Input.dispatchTouchEvent',{type,touchPoints:y===undefined?[]:[{x:box.x+point.x,y:box.y+y}]});
      await finger('touchStart',point.y-10);
      await finger('touchMove',point.y);
      await finger('touchMove',point.y+10);
      await finger('touchEnd');
      assert.ok(await sample()>before,'Finger input should write on the mobile demo');
      await cdp.detach();
    }

    assert.equal(await page.locator('.home-masthead nav, .home-practice-cap, .home-demo-hint, .home-login > p').count(),0);
    for(const width of [320,791,1440,390]){
      await page.setViewportSize({width,height:744});
      const fits=await page.locator('.home-intro h1').evaluate(async heading=>{
        await document.fonts.ready;
        const text=document.createRange();
        text.selectNodeContents(heading);
        return text.getClientRects().length===1 && text.getBoundingClientRect().right<=heading.getBoundingClientRect().right+1;
      });
      assert.ok(fits, 'Goodnotebility should fit its column at '+width+'px');
    }
    await page.getByRole('heading',{name:'从第一笔到下一步'}).scrollIntoViewIfNeeded();
    assert.ok(await page.locator('.write-home').evaluate(el=>el.scrollTop>0));
    assert.equal(await page.getByRole('link',{name:'隐私权政策'}).getAttribute('href'),'/write/Privacy');
    assert.equal(await page.getByRole('link',{name:'服务条款'}).getAttribute('href'),'/write/Privacy/public');
    await page.reload();
    await board.waitFor();
    assert.equal(await undo.isDisabled(),true);
    assert.equal(await sample(),before);
    assert.deepEqual(await page.evaluate(()=>[localStorage.length,sessionStorage.length]),[0,0]);
    assert.deepEqual(errors,[]);
    if(!live){
      await fixtureSession(page,url);
      await page.goto(url+'index.html');
      await page.getByRole('heading',{name:'Goodnotebility',exact:true}).waitFor();
      await page.getByRole('link',{name:'打开个人画板',exact:true}).click();
      await page.waitForURL('**/write/open.html');
      await page.getByRole('button',{name:'设置'}).waitFor();
      await enter(page,url);
      assert.equal(await page.locator('.write-home').count(),0);
      await page.getByRole('button',{name:'设置'}).waitFor();
    }
    await page.close();

    const motion=await browser.newPage({locale:'en-GB',viewport:{width:1280,height:900},serviceWorkers:'block'});
    await motion.goto(url+'index.html');
    await motion.getByRole('heading',{name:'Goodnotebility',exact:true}).waitFor();
    await motion.getByRole('button',{name:'Sign in with Google'}).waitFor();
    assert.equal(await motion.locator('.home-paper-reveal').evaluate(el=>getComputedStyle(el).animationName),'home-paper');
    await motion.evaluate(()=>{
      window.firstSweepFrame=new Promise(resolve=>{
        const root=document.documentElement;
        const observer=new MutationObserver(()=>{
          if(!root.hasAttribute('data-sweep'))return;
          observer.disconnect();
          requestAnimationFrame(()=>resolve(root.hasAttribute('data-sweep')));
        });
        observer.observe(root,{attributes:true,attributeFilter:['data-sweep']});
      });
    });
    await motion.getByRole('link',{name:'Try a stroke'}).click();
    if(await motion.evaluate(()=>typeof document.startViewTransition==='function')){
      await motion.waitForFunction(()=>document.querySelector('style[data-sweep-css]'));
      assert.equal(await motion.evaluate(()=>window.firstSweepFrame),true);
    }
    await motion.waitForFunction(()=>document.activeElement?.id==='try-write');
    await motion.locator('.home-feature-list article').first().scrollIntoViewIfNeeded();
    await motion.waitForFunction(()=>document.querySelectorAll('.home-feature-list [data-reveal=visible]').length===3);
    await motion.close();
    const reader=await browser.newPage({javaScriptEnabled:false,viewport:{width:320,height:744}});
    const response=await reader.goto(url);
    const markup=await response.text();
    assert.equal(response.status(),200);
    assert.match(markup,/<h1>Goodnotebility<\/h1>/);
    assert.match(markup,/open-source app for handwritten notes, drawing and PDF annotation/);
    assert.match(markup,/non-consensual intimate imagery/);
    await reader.getByRole('heading',{name:'Goodnotebility',exact:true}).waitFor();
    assert.equal(await reader.locator('script').count(),0);
    assert.equal(await reader.evaluate(()=>document.documentElement.scrollWidth),320);
    assert.equal(await reader.getByRole('link',{name:'Privacy Policy',exact:true}).getAttribute('href'),'/write/Privacy');
    assert.equal(await reader.getByRole('link',{name:'Terms of Service',exact:true}).getAttribute('href'),'/write/Privacy/public');
    assert.equal(await reader.getByRole('link',{name:'Open the web app',exact:true}).getAttribute('href'),'/write/open.html');
    assert.equal(await reader.getByRole('link',{name:'Try the practice board',exact:true}).getAttribute('href'),'/write/index.html#try-write');
    await reader.close();
    console.log(name,'home content, true canvas ink, after-scroll placement, undo, redo, reload and motion passed');
  }finally{
    if(server)await server.close();
    console.log(name,'home elapsed ms',Math.round(performance.now()-started));
  }
}

if(process.argv[1] && import.meta.url===pathToFileURL(process.argv[1]).href){
  for(const name of (process.env.WRITE_ENGINES || 'chromium,webkit').split(',')){
    const browser=await ({chromium,webkit})[name].launch(name==='webkit'?{executablePath:process.env.WRITE_WEBKIT}:{});
    try{await checkHome(name,browser,process.env.WRITE_PUBLIC_URL);}
    finally{await browser.close();}
  }
}
