import assert from 'node:assert/strict';
import {chromium} from 'playwright';
import {preview,enter} from '../fixtures/accounts.mjs';
import {frame} from '../fixtures/chatkit-events.mjs';
import {boardContext,finalizeProposal} from '../../server/canvas-tools.mjs';

const server=await preview({preview:{host:'127.0.0.1',port:0}});
const browser=await chromium.launch();
const page=await browser.newPage({locale:'zh-CN',viewport:{width:1060,height:780},serviceWorkers:'block',reducedMotion:'reduce'});
page.setDefaultTimeout(9000);
const errors=[],asks=[];
const button=name=>page.getByRole('button',{name,exact:true});
const file='周三习题.png';
const send=async text=>{
  const q=page.getByRole('textbox',{name:'向画布助教提问'});
  await q.fill(text);await q.press('Enter');
};
const saved=()=>page.waitForFunction(()=>document.querySelector('.saved')?.textContent==='已存本机');
const textBlock=()=>page.evaluate(()=>new Promise(resolve=>{
  const r=indexedDB.open(window.personalDatabase());
  r.onsuccess=()=>{
    const db=r.result,q=db.transaction('strokes').objectStore('strokes').getAll();
    q.onsuccess=()=>{db.close();resolve(q.result.find(v=>v.tool==='text'));};
  };
}));
try{
  page.on('pageerror',e=>errors.push(e.message));
  await page.route('**/write/api/ask',async r=>{
    const body=r.request().postDataJSON();
    asks.push(body);
    const catalog=body.board;
    let action;
    const read=catalog?.reads[0];
    if(catalog){
      const entry=catalog.items.find(e=>e.kind===(body.question.includes('文字')?'text_block':'image'));
      if(!read)action={kind:'inspect',ref:entry.ref,page:1};
      else if(entry.kind==='text_block')action={kind:'edit',ref:entry.ref,change:{action:'rewrite',text:'修改后的答案'}};
    }
    await r.fulfill({contentType:'text/event-stream',body:action?frame('proposal',finalizeProposal(action)):
      frame('delta',catalog?'图中算式的答案是 85。':'仅查看截图。')+frame('done',null)});
  });
  await enter(page,server.resolvedUrls.local[0]);await page.locator('.paper.ready').waitFor();
  await button('文字').click();await page.mouse.click(210,180);
  await page.getByLabel('编辑画布文字').fill('待修改的答案');await page.keyboard.press('Control+Enter');await saved();
  const original=await textBlock();
  const buffer=Buffer.from(await page.evaluate(()=>{
    const c=document.createElement('canvas');c.width=400;c.height=260;
    const g=c.getContext('2d');g.font='32px sans-serif';g.fillText('47+38=?',100,120);
    return c.toDataURL().split(',')[1];
  }),'base64');
  await page.getByLabel('导入本机文件',{exact:true}).setInputFiles({name:file,mimeType:'image/png',buffer});
  await button('添加到当前画板').click();await button('确认放置').click();await saved();
  await page.mouse.move(170,360);await page.mouse.wheel(0,2600);
  await page.locator('img.document-page').waitFor({state:'detached'});
  await button('搜索 · 询问画布助教').click();
  assert.equal(await page.locator('.scope input').isChecked(),false);
  await page.locator('.scope input').check();
  await send('图片里的算式答案是多少？');await page.getByText('图中算式的答案是 85。').waitFor();
  const index=asks[0].board;
  assert.equal(index.reads.length,0);
  assert.equal(index.items.find(e=>e.name===file).visible,false);
  assert(!JSON.stringify(index).includes('data:'));
  assert.match(asks[1].board.reads[0].image,/^data:image\/jpeg/);
  assert(!JSON.stringify(asks).includes('application/octet-stream'));
  assert.equal(boardContext(asks[1].board,()=>true).pages.length,1);
  assert.equal(boardContext({...index,reads:[{ref:999,page:1,text:'bad'}]},()=>true),undefined);
  await page.locator('.source').click();
  await page.locator('img.document-page').waitFor();
  await send('把文字改成修改后的答案');await button('应用到原件').waitFor();
  if(process.env.AUDIT)await page.screenshot({path:process.env.AUDIT+'/board-preview.png'});
  assert.equal((await textBlock()).text,original.text);
  assert.equal(asks[3].board.reads[0].text,original.text);
  await button('应用到原件').click();await saved();
  assert.deepEqual(await textBlock(),{...original,text:'修改后的答案'});
  await send('再改一次文字');await button('应用到原件').waitFor();
  await button('撤销').click();await saved();
  await button('应用到原件').click();
  await page.getByText('原件已变化，请重新提问').waitFor();
  assert.deepEqual(await textBlock(),original);
  await page.locator('.scope input').uncheck();await send('这是什么？');
  await page.getByText('仅查看截图。').waitFor();
  assert(!asks.at(-1).board);
  await button('关闭画布助教').click();
  await button('搜索 · 询问画布助教').click();
  await page.locator('.scope input').waitFor();
  assert.equal(await page.locator('.scope input').isChecked(),false);
  assert.deepEqual(await textBlock(),original);
  assert.deepEqual(errors,[]);
  console.log('Offscreen lookup, sources, preview, in-place edit, undo and scope passed');
}catch(error){
  console.error('Requests:',asks.length,'Errors:',errors);
  if(process.env.AUDIT)await page.screenshot({path:process.env.AUDIT+'/board-failed.png'});
  throw error;
}finally{await browser.close();await server.close();}
