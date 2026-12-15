import assert from 'node:assert/strict';
import {chromium} from 'playwright';
import {preview,enter} from '../fixtures/accounts.mjs';
import {frame} from '../fixtures/chatkit-events.mjs';
import {exerciseSource,requestedPlacement,storedExercise} from '../../src/assistant/intelligent-answer.ts';

for(const text of ['把表格加到画板','请加入画板','把总结写到画板上','画一次函数并加入画板','把旁注加到首屏','Please put it on my board.']){
  assert(requestedPlacement(text),text);
}
for(const text of ['不要加入画板','只解释，别插入','如果加入画板','如何加入画板','生成一张表格','Please do not put it on my board.']){
  assert(!requestedPlacement(text),text);
}
const program='root = Flashcard("三角形面积？", "底乘高除以二")';
assert.equal(exerciseSource(storedExercise(program)),program);
assert.equal(exerciseSource('bad'),undefined);
assert.equal(storedExercise('root = '+'x'.repeat(16000)),undefined);

const server=await preview({preview:{host:'127.0.0.1',port:0}});
const browser=await chromium.launch();
try{
  const page=await browser.newPage({locale:'zh-CN',viewport:{width:1080,height:750},serviceWorkers:'block'});
  page.setDefaultTimeout(9000);
  const btn=name=>page.getByRole('button',{name,exact:true});
  const send=async text=>{
    const q=page.getByLabel('向画布助教提问');
    await q.fill(text);await q.press('Enter');
  };
  const answer='面积公式\n\n```openui\n'+program+'\n```';
  await page.route('**/write/api/ask',async route=>{
    const data=route.request().postDataJSON();
    assert.equal(data.board,undefined);
    const result=data.question.startsWith('不要')?frame('proposal',{kind:'text',text:'仅预览',place:true}):frame('delta',answer);
    await route.fulfill({contentType:'text/event-stream',body:result+frame('done')});
  });
  await enter(page,server.resolvedUrls.local[0]);await page.locator('.paper.ready').waitFor();
  await btn('搜索 · 询问画布助教').click();
  await page.locator('.scope input').uncheck();
  await send('不要加入画板');
  await btn('加入画板').waitFor();
  assert.equal(await btn('已加入画板').count(),0);
  await send('给我一张闪卡');
  await btn('加入画板').nth(1).click();
  await btn('已加入画板').waitFor();
  await btn('关闭画布助教').click();
  await btn('互动练习').waitFor();
  await page.waitForFunction(()=>document.querySelector('.saved')?.textContent==='已存本机');
  await page.reload();await page.locator('.paper.ready').waitFor();
  const center=await page.evaluate(async()=>{
    const db=await new Promise(r=>{const req=indexedDB.open(window.personalDatabase());req.onsuccess=()=>r(req.result);});
    const items=await new Promise(r=>{const req=db.transaction('strokes').objectStore('strokes').getAll();req.onsuccess=()=>r(req.result);});db.close();
    const text=items.find(i=>i.tool==='text' && i.milesExercise);
    if(!text || items.length!==1 || text.text!=='面积公式')throw Error('Unexpected board text');
    const m=new DOMMatrix(getComputedStyle(document.querySelector('.document-layer')).transform);
    const p=new DOMPoint(text.x+10,text.y+10).matrixTransform(m);
    return {x:p.x,y:p.y};
  });
  await page.keyboard.press('v');
  await page.mouse.click(center.x,center.y);
  await btn('互动练习').click();
  const flash=page.locator('dialog.exercise button[aria-pressed]').first();
  await flash.click();assert.equal(await flash.getAttribute('aria-pressed'),'true');
  await page.keyboard.press('Escape');
  await page.locator('dialog.exercise').waitFor({state:'hidden'});
  console.log('Screen-only opt-out, explicit placement and local flashcard round trip passed');
}finally{await browser.close();await server.close();}
