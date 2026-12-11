import assert from 'node:assert/strict';
import {chromium,webkit} from 'playwright';
import {preview,enter} from './accounts.mjs';
import {frame} from './chatkit-events.mjs';

const server=await preview({preview:{host:'127.0.0.1',port:0}});
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/';
const markdown='**边长**与*面积*\n\n| 边 | 面积 |\n|---|---|\n| 3 | 9 |';
const program='root = Col([Slider($side, 1, 12, 1, "边长"), Text("面积 = " + ($side * $side)), Flashcard("三角形面积？", "底乘高除以二")])\n$side = 3';
const answer=markdown+'\n\n```openui\n'+program+'\n```';
async function exercise(engine){
  const browser=await ({chromium,webkit})[engine].launch(engine==='webkit'?{executablePath:process.env.WRITE_WEBKIT}:{});
  try{
    const page=await browser.newPage({viewport:{width:980,height:740},serviceWorkers:'block'});
    const errors=[];
    page.on('pageerror',e=>errors.push(e.message));
    await page.route('**/write/api/ask',async r=>{
      assert.equal(r.request().postDataJSON().protocol,'chatkit');
      await r.fulfill({contentType:'text/event-stream',body:frame('thinking')+frame('delta',answer)+frame('done')});
    });
    await enter(page,url);await page.locator('.paper.ready').waitFor();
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
    const before=await card.boundingBox(),move=await card.locator('.move-chat').boundingBox();
    await page.mouse.move(move.x+12,move.y+12);await page.mouse.down();await page.mouse.move(move.x+56,move.y+32,{steps:4});await page.mouse.up();
    const after=await card.boundingBox();assert(after.x>before.x+30);
    await card.getByRole('button',{name:'缩放聊天框'}).focus();await page.keyboard.press('ArrowLeft');
    const small=await card.boundingBox();assert(small.width<after.width);
    await page.mouse.move(84,470);await page.mouse.down();await page.mouse.move(186,508,{steps:8});await page.mouse.up();
    await card.getByRole('button',{name:'加入画板',exact:true}).click();
    await card.getByRole('button',{name:'已加入画板'}).waitFor();
    await page.waitForFunction(async md=>{
      const db=await new Promise(r=>{const req=indexedDB.open('miles-write-notebook');req.onsuccess=()=>r(req.result);});
      const items=await new Promise(r=>{const req=db.transaction('strokes').objectStore('strokes').getAll();req.onsuccess=()=>r(req.result);});db.close();
      return items.some(i=>i.text===md) && items.some(i=>Array.isArray(i.points) && i.points.length>1);
    },markdown);
    const saved=await card.boundingBox();
    await page.reload();await card.waitFor();await card.locator('.intelligent button[aria-pressed]').first().waitFor();
    const restored=await card.boundingBox();assert(Math.abs(restored.x-saved.x)<2 && Math.abs(restored.width-saved.width)<2);
    assert.deepEqual(errors,[]);console.log(engine,'animation, interactive controls, rich table, move/scale, writing, import and restore passed');
  }finally{await browser.close();}
}
try{for(const engine of ['chromium','webkit'])await exercise(engine);}finally{await server.close();}
