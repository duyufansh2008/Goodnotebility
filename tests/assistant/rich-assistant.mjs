import assert from 'node:assert/strict';
import {PDFDocument} from 'pdf-lib';
import {chromium,webkit} from 'playwright';
import {preview,enter} from '../fixtures/accounts.mjs';
import {frame} from '../fixtures/chatkit-events.mjs';

const server=await preview({preview:{host:'127.0.0.1',port:0}});
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/';
const markdown='**边长**与*面积*\n\n| 边 | 面积 |\n|---|---|\n| 3 | 9 |';
const program='root = Col([Slider($side, 1, 12, 1, "边长"), Text("面积 = " + ($side * $side)), Flashcard("三角形面积？", "底乘高除以二")])\n$side = 3';
const answer=markdown+'\n\n```openui\n'+program+'\n```';
async function mobileGestures(browser,engine){
  const page=await browser.newPage({locale:'zh-CN',viewport:{width:390,height:760},hasTouch:true,isMobile:true,deviceScaleFactor:3,serviceWorkers:'block'});
  try{
    await enter(page,url);
    await page.getByRole('button',{name:'搜索 · 询问画布助教'}).click();
    const card=page.locator('.assistant-frame[data-stage=ready]');
    await card.getByRole('button',{name:/讲解当前画面/}).waitFor();
    const body=await card.locator('.body').boundingBox();
    const x=Math.round(body.x+body.width/2),y=Math.round(body.y+body.height/2);
    const client=engine==='chromium'?await page.context().newCDPSession(page):null;
    const touch=async(type,xs)=>{
      if(client){
        await client.send('Input.dispatchTouchEvent',{type,touchPoints:xs.map((cx,i)=>({id:i,x:cx,y,radiusX:6,radiusY:6}))});
      }else{
        await card.locator('.body').evaluate((el,{type,xs,y})=>{
          const touches=xs.map((cx,i)=>({identifier:i,clientX:cx,clientY:y,target:el}));
          const e=new Event(type.toLowerCase(),{bubbles:true,cancelable:true});
          for(const name of ['touches','targetTouches','changedTouches'])Object.defineProperty(e,name,{value:touches});
          el.dispatchEvent(e);
        },{type,xs,y});
      }
      await page.evaluate(()=>new Promise(requestAnimationFrame));
    };
    const before=await card.boundingBox();
    await touch('touchStart',[x]);await touch('touchMove',[x+32]);await touch('touchEnd',[]);
    const pan=await card.boundingBox();assert(Math.abs(pan.x-before.x-32)<2);
    const camera=()=>page.locator('.document-layer').evaluate(el=>el.style.transform);
    const fixed=await camera();
    await touch('touchStart',[x-36,x+36]);await touch('touchMove',[x-54,x+54]);await touch('touchEnd',[]);
    const scaled=await card.boundingBox();assert(scaled.width>pan.width*1.25);assert.equal(await camera(),fixed);
    // The signed-in board owns the pose. Older unscoped data must not
    // replace the current account's conversation when the page reloads.
    const readPose=()=>page.evaluate(()=>JSON.parse(localStorage.getItem('miles-write-board-chat-1:fixture-person')));
    const saved=await readPose();
    assert(saved?.id && saved.scale>1.25);
    await page.evaluate(()=>{
      localStorage.setItem('miles-write-open-chat-1',crypto.randomUUID());
      localStorage.setItem('miles-write-assistant-frame-1',JSON.stringify({x:0,y:0,scale:1}));
    });
    await page.reload();await card.waitFor();
    assert.deepEqual(await readPose(),saved);
    assert(Math.abs((await card.boundingBox()).width-scaled.width)<2);
    console.log(engine,'mobile paper pan, chat pinch and account-scoped pose restoration passed');
  }finally{await page.close();}
}
async function exercise(engine){
  const browser=await ({chromium,webkit})[engine].launch(engine==='webkit'?{executablePath:process.env.WRITE_WEBKIT}:{});
  try{
    const page=await browser.newPage({locale:'zh-CN',viewport:{width:980,height:740},serviceWorkers:'block'});
    const errors=[];
    page.on('pageerror',e=>errors.push(e.message));
    await page.route('**/write/api/ask',async r=>{
      assert.equal(r.request().postDataJSON().protocol,'chatkit');
      await r.fulfill({contentType:'text/event-stream',body:frame('thinking')+frame('delta',answer)+frame('done')});
    });
    await enter(page,url);await page.locator('.paper.ready').waitFor();
    const pdf=await PDFDocument.create();pdf.addPage([280,380]).drawText('Canvas reference');
    await page.getByLabel('导入本机文件',{exact:true}).setInputFiles({name:'reference.pdf',mimeType:'application/pdf',buffer:Buffer.from(await pdf.save())});
    await page.getByRole('button',{name:'添加到当前画板'}).click();await page.getByRole('button',{name:'确认放置'}).click();
    await page.locator('.document-page[aria-label="reference.pdf · 1"] > canvas').waitFor();
    await page.evaluate(()=>{
      window.stages=[];
      const read=()=>{const s=document.querySelector('.assistant-frame')?.dataset.stage;if(s && !window.stages.includes(s))window.stages.push(s);};
      new MutationObserver(read).observe(document.body,{subtree:true,childList:true,attributes:true,attributeFilter:['data-stage']});
    });
    await page.mouse.move(362,305);await page.mouse.down();
    for(let i=1;i<=50;i++){const a=4*Math.PI*i/50;await page.mouse.move(350+12*Math.cos(a),305+10*Math.sin(a));}
    await page.locator('.assistant-frame').waitFor({state:'attached'});await page.mouse.up();
    const card=page.locator('.assistant-frame[data-stage=ready]');await card.waitFor();
    assert.deepEqual(await page.evaluate(()=>window.stages),['flower','outline','details','ready']);
    await card.locator('.answer table').waitFor();
    assert.equal(await card.locator('.answer strong').first().innerText(),'边长');
    assert.equal(await card.locator('.answer em').innerText(),'面积');
    const flash=card.locator('.intelligent button[aria-pressed]').first();
    await flash.click();assert.equal(await flash.getAttribute('aria-pressed'),'true');
    const slider=card.locator('input[type=range]');await slider.focus();await page.keyboard.press('ArrowRight');
    await card.getByText('面积 = 16',{exact:true}).waitFor();
    const geometry=()=>card.evaluate(el=>{
      const doc=document.querySelector('.document-page'),world=doc.parentElement;
      if(el.parentElement!==world ||
        world.compareDocumentPosition(document.querySelector('.paper'))!==Node.DOCUMENT_POSITION_FOLLOWING)
        throw Error('Chat and PDF must occupy the same board surface below the ink');
      const a=el.getBoundingClientRect(),b=doc.getBoundingClientRect();
      return {x:a.x,y:a.y,w:a.width,dx:b.x,dy:b.y,dw:b.width};
    });
    const start=await geometry();
    await page.mouse.move(92,520);await page.mouse.wheel(60,70);
    await page.waitForFunction(x=>Math.abs(document.querySelector('.assistant-frame').getBoundingClientRect().x-x)>10,start.x);
    const pan=await geometry();
    assert(Math.abs((pan.x-start.x)-(pan.dx-start.dx))<1 && Math.abs((pan.y-start.y)-(pan.dy-start.dy))<1);
    // A trackpad pinch that starts on the answer must zoom the paper and its PDF as well.
    await card.locator('.answer').dispatchEvent('wheel',{deltaY:-15,ctrlKey:true,clientX:420,clientY:360});
    await page.waitForFunction(w=>document.querySelector('.assistant-frame').getBoundingClientRect().width>w+10,pan.w);
    const zoom=await geometry(),ratio=zoom.w/pan.w;
    assert(Math.abs(zoom.dw/pan.dw-ratio)<.01 && Math.abs((zoom.x-zoom.dx)-(pan.x-pan.dx)*ratio)<1);
    await card.locator('.answer').dispatchEvent('wheel',{deltaY:15,ctrlKey:true,clientX:420,clientY:360});
    await page.mouse.move(90,520);await page.mouse.wheel(-60,-70);
    await page.waitForFunction(x=>Math.abs(document.querySelector('.assistant-frame').getBoundingClientRect().x-x)<1,start.x);
    // Ink over the printed answer lives in the board, just like a PDF annotation.
    await card.locator('.body').evaluate(el=>{el.scrollTop=0;});
    await card.locator('.answer strong').first().scrollIntoViewIfNeeded();
    const penStart=await card.locator('.answer strong').first().evaluate(el=>{
      const r=el.getBoundingClientRect();return {x:r.x+4,y:r.y+r.height/2};
    });
    await page.evaluate(({x,y})=>{
      const target=document.elementFromPoint(x,y);
      if(!target?.closest('.answer'))throw Error('Expected to hit the answer directly, got '+target?.tagName+' '+target?.className);
      const fire=(node,type,dx,buttons)=>node.dispatchEvent(new PointerEvent(type,{bubbles:true,cancelable:true,
        pointerType:'pen',isPrimary:true,pointerId:71,clientX:x+dx,clientY:y,button:0,buttons,pressure:buttons ? .65 : 0}));
      fire(target,'pointerdown',0,1);fire(target,'pointermove',12,1);fire(target,'pointermove',24,1);fire(target,'pointerup',24,0);
    },penStart);
    await page.waitForFunction(async({x,y})=>{
      const world=new DOMMatrix(getComputedStyle(document.querySelector('.document-layer')).transform);
      const p=new DOMPoint(x,y).matrixTransform(world.inverse());
      const db=await new Promise(r=>{const q=indexedDB.open(window.personalDatabase());q.onsuccess=()=>r(q.result);});
      const items=await new Promise(r=>{const q=db.transaction('strokes').objectStore('strokes').getAll();q.onsuccess=()=>r(q.result);});
      db.close();return items.some(s=>s.tool==='pencil' && Math.abs(s.points[0].x-p.x)<1 && Math.abs(s.points[0].y-p.y)<1);
    },penStart);
    const before=await card.boundingBox(),move=await card.locator('.move-chat').boundingBox();
    await page.mouse.move(move.x+12,move.y+12);await page.mouse.down();await page.mouse.move(move.x+56,move.y+32,{steps:4});await page.mouse.up();
    const after=await card.boundingBox();assert(after.x>before.x+30);
    await card.getByRole('button',{name:'缩放聊天框'}).focus();await page.keyboard.press('ArrowLeft');
    const small=await card.boundingBox();assert(small.width<after.width);
    await page.mouse.move(84,470);await page.mouse.down();await page.mouse.move(186,508,{steps:8});await page.mouse.up();
    await card.getByRole('button',{name:'加入画板',exact:true}).click();
    await card.getByRole('button',{name:'已加入画板'}).waitFor();
    await page.waitForFunction(async md=>{
      const db=await new Promise(r=>{const req=indexedDB.open(window.personalDatabase());req.onsuccess=()=>r(req.result);});
      const items=await new Promise(r=>{const req=db.transaction('strokes').objectStore('strokes').getAll();req.onsuccess=()=>r(req.result);});db.close();
      return items.some(i=>i.text===md && i.milesExercise) && items.some(i=>Array.isArray(i.points) && i.points.length>1);
    },markdown);
    const saved=await card.boundingBox();
    await page.reload();await card.waitFor();await card.locator('.intelligent button[aria-pressed]').first().waitFor();
    const restored=await card.boundingBox();assert(Math.abs(restored.x-saved.x)<2 && Math.abs(restored.width-saved.width)<2);
    const worldPose=()=>card.evaluate(el=>[el.style.left,el.style.top,el.style.width,el.style.height,el.style.transform]);
    const pose=await worldPose();
    await page.setViewportSize({width:560,height:620});assert.deepEqual(await worldPose(),pose);
    await page.mouse.move(60,540);await page.mouse.wheel(1700,1200);
    await page.waitForFunction(()=>document.querySelector('.assistant-frame').getBoundingClientRect().right<0);
    await page.getByRole('button',{name:'搜索 · 询问画布助教'}).click();
    await page.waitForFunction(()=>document.querySelector('.assistant-frame').getBoundingClientRect().left>=0);
    assert.deepEqual(await worldPose(),pose);
    await card.getByRole('button',{name:'关闭画布助教'}).click();await card.waitFor({state:'detached'});
    await page.reload();await page.locator('.paper.ready').waitFor();assert.equal(await card.count(),0);
    assert.deepEqual(errors,[]);await mobileGestures(browser,engine);console.log(engine,'animation, interactive controls, rich table, move/scale, writing, import and restore passed');
  }finally{await browser.close();}
}
try{for(const engine of ['chromium','webkit'])await exercise(engine);}finally{await server.close();}
