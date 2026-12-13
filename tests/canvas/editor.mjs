import assert from 'node:assert/strict';
import { chromium, webkit } from 'playwright';
import { preview, enter } from '../fixtures/accounts.mjs';

async function run(engine,name){
  // This test edits and deletes published notes, so each engine gets an isolated journal.
  const server=await preview({preview:{host:'127.0.0.1',port:0}});
  const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/';
  const browser=await engine.launch(name==='webkit' && process.env.WRITE_WEBKIT ? {executablePath:process.env.WRITE_WEBKIT}:{});
  try{
    const ctx=await browser.newContext({locale:'zh-CN',viewport:{width:1024,height:768},hasTouch:true});
    const p=await ctx.newPage();p.setDefaultTimeout(9000);
    await p.addInitScript(()=>{

      const seen={start:0,elapsed:0,changes:0};window.revealTrace=seen;
      new MutationObserver(batch=>{
        for(const r of batch){
          if(r.target.matches?.('.type-reveal') && r.type==='attributes'){
            seen.changes++;
          }
          if([...r.addedNodes].some(n=>n.className==='type-reveal'))seen.start=performance.now();
          if(seen.start && [...r.removedNodes].some(n=>n.className==='type-reveal'))seen.elapsed=performance.now()-seen.start;
        }
      }).observe(document,{subtree:true,attributes:true,childList:true,attributeFilter:['style']});
    });
    const errors=[];p.on('pageerror',e=>errors.push(e.message));
    const button=s=>p.getByRole('button',{name:s,exact:true});
    const saved=()=>p.waitForFunction(()=>document.querySelector('.saved') && ['已存本机','已同步','离线副本 · 只读'].includes(document.querySelector('.saved').textContent));
    const rows=async()=>p.url().endsWith('changes.html') && !await p.evaluate(()=>!navigator.onLine)
      ? (await (await p.request.get(url+'api/journal')).json()).changes.map(r=>r[1]).filter(Boolean).sort((a,b)=>a.id.localeCompare(b.id))
      : p.evaluate(async()=>{
      const name=location.pathname.endsWith('changes.html')?'miles-write-shared-cache':window.personalDatabase();
      const db=await new Promise(r=>{const q=indexedDB.open(name);q.onsuccess=()=>r(q.result);});
      try{return await new Promise(r=>{const q=db.transaction('strokes').objectStore('strokes').getAll();q.onsuccess=()=>r(q.result);});}finally{db.close();}
    });
    const stroke=async(x,y,dx=58,dy=2)=>{await p.mouse.move(x,y);await p.mouse.down();await p.mouse.move(x+dx,y+dy,{steps:3});await p.mouse.up();await saved();};
    const box=p.getByRole('textbox',{name:'编辑画布文字'});
    await enter(p,url,'admin');await saved();assert.equal(await p.getByRole('slider').count(),0);
    await button('铅笔').click();await button('红色').click();await stroke(100,130);
    assert.equal((await rows())[0].color,'#c84549');assert.equal(await p.locator('#tool-options').count(),0);
    await button('荧光笔').click();await button('蓝色').click();await stroke(100,200);assert.equal((await rows()).at(-1).color,'#265ebb');
    await button('橡皮').click();assert.equal(await p.locator('#tool-options input[type=color]').count(),0);assert.equal(await p.getByRole('slider').count(),1);
    await p.mouse.move(400,330);
    await p.locator('.tip-outline').waitFor();
    const tip=await p.locator('.tip-outline').evaluate(el=>({tag:el.tagName,w:el.getBoundingClientRect().width,m:new DOMMatrix(getComputedStyle(el).transform).a,round:getComputedStyle(el).borderRadius}));
    assert.ok(tip.tag==='I' && tip.w>=25 && tip.m===1 && tip.round==='50%',JSON.stringify(tip));
    await p.locator('.paper').evaluate(c=>c.dispatchEvent(new PointerEvent('pointermove',{pointerType:'pen',pointerId:808,clientX:400,clientY:330,tiltX:25})));
    assert.ok(await p.locator('.barrel-shadow').isVisible());
    if(process.env.WRITE_SCREENSHOT)await p.screenshot({path:process.env.WRITE_SCREENSHOT+'-'+name+'-eraser.png'});
    await button('文字').click();await p.touchscreen.tap(176,286);await box.fill('第一行\nSecond line');
    await box.press('Control+Enter');await saved();assert.equal((await rows()).at(-1).text,'第一行\nSecond line');
    await p.mouse.click(184,298);await box.fill('再次编辑');await button('完成文字编辑').click();await saved();
    assert.equal((await rows()).at(-1).text,'再次编辑');
    await button('撤销').click();await saved();assert.equal((await rows()).at(-1).text,'第一行\nSecond line');
    await button('重做').click();await saved();assert.equal((await rows()).at(-1).text,'再次编辑');
    const mainRows=await rows();
    await p.getByRole('combobox').click();
    await p.getByRole('option',{name:'设置',exact:true}).click();
    await button('查看更新日志').click();
    await p.waitForFunction(()=>window.revealTrace?.elapsed>0);
    const elapsed=await p.evaluate(()=>window.revealTrace);
    assert.ok(elapsed.changes>4 && elapsed.elapsed>=950 && elapsed.elapsed<1550,JSON.stringify(elapsed));
    const original=await rows();const title=original.find(s=>s.text==='画布更新记录');assert.ok(title);
    const titleAlpha=()=>p.locator('.paper').evaluate((c,t)=>{
      const r=c.width/c.clientWidth;
      const data=window.paperPixels(c).getImageData(t.x*r,t.y*r,140*r,48*r).data;
      let total=0;for(let i=3;i<data.length;i+=4)total+=data[i];return total;
    },title);
    const visible=await titleAlpha();assert.ok(visible>1000);
    await button('橡皮').click();const width=p.getByRole('slider',{name:'橡皮粗细'});
    await width.focus();await p.keyboard.press('End');
    await stroke(title.x-5,title.y+24,160,0);
    await p.waitForFunction(()=>new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(()=>r(true)))));
    assert.ok(await titleAlpha()<visible*.1,'new eraser covers the original journal letters');
    await button('撤销').click();await saved();
    await button('文字').click();await p.mouse.click(title.x+30,title.y+22);await box.fill('');
    await box.press('Control+Enter');await saved();assert.ok(!(await rows()).some(s=>s.id===title.id));
    await p.reload();await saved();assert.ok(!(await rows()).some(s=>s.id===title.id));
    await button('铅笔').click();await stroke(100,350);assert.equal((await rows()).at(-1).tool,'pencil');
    // The only personal board may acquire a local title while opening settings.
    await p.getByRole('combobox').click();
    await p.getByRole('option',{name:/^(画板 1|第一行|再次编辑)$/}).click();
    await saved();assert.deepEqual(await rows(),mainRows);
    await p.waitForFunction(()=>/\/sw-[\da-f]+\.js$/.test(navigator.serviceWorker.controller?.scriptURL??''));
    await ctx.setOffline(true);await p.goto(new URL('changes.html',url).href);await saved();
    assert.ok(!(await rows()).some(s=>s.id===title.id));
    assert.deepEqual(errors,[]);console.log(name,'mouse, cursor, color, text editing, journal isolation, deletion, offline and animation',elapsed);
  }finally{await browser.close();await server.close();}
}
for(const [engine,name] of [[chromium,'chromium'],[webkit,'webkit']])await run(engine,name);
