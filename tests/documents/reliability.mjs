import assert from 'node:assert/strict';
import {chromium} from 'playwright';
import {preview,enter} from '../fixtures/accounts.mjs';

const server=await preview({preview:{host:'127.0.0.1',port:0}});
const root='http://127.0.0.1:'+server.httpServer.address().port+'/write/';
const browser=await chromium.launch();
try{
  const page=await browser.newPage({locale:'zh-CN',reducedMotion:'reduce'});
  page.setDefaultTimeout(12000);
  await page.goto(root);
  await page.waitForFunction(()=>navigator.serviceWorker.controller!==null);
  const files=()=>page.evaluate(async()=>{
    const name=(await caches.keys()).find(k=>k.startsWith('miles-write-offline-'));
    return (await (await caches.open(name)).keys()).map(req=>req.url);
  });
  const core=await files();
  assert(!core.some(url=>/pdf-resources-|intelligent-view-|presentation-import-/.test(url)));
  await enter(page,root);
  const btn=name=>page.getByRole('button',{name,exact:true});
  const saved=()=>page.waitForFunction(()=>document.querySelector('.saved')?.textContent==='已存本机');
  await btn('文字').click();
  const field=page.getByRole('textbox',{name:'编辑画布文字'});
  await page.mouse.click(170,230);await field.fill('保留原文');await field.press('Control+Enter');await saved();
  await page.mouse.click(175,238);await field.fill('取消的草稿');await saved();await field.press('Escape');await saved();
  await page.mouse.click(360,330);await field.fill('取消新增');await saved();await field.press('Escape');await saved();
  const texts=await page.evaluate(async()=>{
    const db=await new Promise(resolve=>{const q=indexedDB.open(window.personalDatabase());q.onsuccess=()=>resolve(q.result);});
    const rows=await new Promise(resolve=>{const q=db.transaction('strokes').objectStore('strokes').getAll();q.onsuccess=()=>resolve(q.result);});
    db.close();return rows.map(row=>row.text);
  });
  assert.deepEqual(texts,['保留原文']);
  await btn('设置').click();
  await page.getByText('离线书写、PDF 阅读和公式已就绪',{exact:true}).waitFor();
  const workspace=await files();
  assert(workspace.some(url=>url.includes('pdf-resources-')));
  await btn('下载完整离线包').click();
  await page.getByText('完整离线包已就绪，AI 提问和同步仍需联网',{exact:true}).waitFor();
  const full=await files();
  assert(full.some(url=>url.includes('presentation-import-')));
  console.log('Esc restored saved and new text. Cached files for home, board, full:',core.length,workspace.length,full.length);
}finally{await browser.close();await server.close();}
