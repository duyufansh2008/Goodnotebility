import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {chromium,webkit} from 'playwright';
import {PDFDocument} from 'pdf-lib';
import JSZip from 'jszip';
import {enter,preview} from '../fixtures/accounts.mjs';
import {validProposal,validRows} from '../../shared/assistant-artifacts.ts';

const server=await preview({preview:{host:'127.0.0.1',port:0}});
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/';
import {frame} from '../fixtures/chatkit-events.mjs';
async function makePdf(n){
  const pdf=await PDFDocument.create();for(let i=0;i<n;i++)pdf.addPage([220,160]).drawText('Project '+(i+1),{x:22,y:100});
  return Buffer.from(await pdf.save());
}
const rows=[['物品','数量'],['纸张',3],['=1+1',2]];
const sheet={kind:'sheet',place:false,title:'采购清单',rows};
const graph={kind:'diagram',place:true,title:'一次函数',diagram:{lines:[{points:[[50,345],[50,40]],color:'#1a252b'},{points:[[50,345],[600,345]],color:'#1a252b'},{points:[[50,345],[500,75]],color:'#146a84'}],labels:[{x:450,y:60,text:'y = x'}]}};
assert(validProposal(graph));assert(!validRows([['a'.repeat(241)]]));
assert(!validProposal({...graph,diagram:{...graph.diagram,lines:[{color:'red',points:[[1,2],[3,4]]}]}}));
async function exercise(engine){
  const browser=await ({chromium,webkit})[engine].launch(engine==='webkit' && process.env.WRITE_WEBKIT?{executablePath:process.env.WRITE_WEBKIT}:{});
  try{
    const page=await browser.newPage({locale:'zh-CN',viewport:{width:900,height:680},serviceWorkers:'block'});
    page.setDefaultTimeout(15000);
    const errors=[],names=[],asks=[];
    page.on('pageerror',e=>errors.push(e.message));
    let proposal;
    await page.route('**/write/api/ask',async route=>{
      asks.push(route.request().postDataJSON());
      const text=proposal?.title || proposal?.text || (proposal?.kind==='previous'?'已处理':'三步整理资料。');
      await route.fulfill({contentType:'text/event-stream',body:frame('thinking',null)+frame('delta',text)+(proposal?frame('proposal',proposal):'')+frame('done',null)});
    });
    await page.route('**/write/api/name',async route=>{
      const data=route.request().postDataJSON();names.push(data);
      await route.fulfill({json:{board:'采购计划笔记',file:'采购资料',summary:'这份资料列出了采购内容。'}});
    });
    // This scenario exercises opt-in naming. Keep the product default disabled.
    await page.addInitScript(()=>localStorage.setItem('miles-write-ai-naming:fixture-person','yes'));
    await page.addInitScript(()=>{if(!localStorage.getItem('miles-write-view-v1-1:fixture-person'))localStorage.setItem('miles-write-view-v1-1:fixture-person',JSON.stringify({sizes:{text:32}}));});
    await enter(page,url);await page.locator('.paper.ready').waitFor();
    const btn=name=>page.getByRole('button',{name,exact:true});
    const close=async()=>{await btn('关闭画布助教').click();await page.locator('.assistant-frame').waitFor({state:'hidden'});};
    const open=async()=>{await btn('搜索 · 询问画布助教').click();await page.getByRole('button',{name:/讲解当前画面/}).waitFor();assert.equal(await btn('总结并命名画板').count(),0);};
    const send=async text=>{const q=page.getByRole('textbox',{name:'向画布助教提问'});await q.fill(text);await q.press('Enter');};
    async function all(){
      return page.evaluate(()=>new Promise((resolve,reject)=>{
        const req=indexedDB.open(window.personalDatabase());req.onsuccess=()=>{
          const db=req.result,q=db.transaction('strokes').objectStore('strokes').getAll();q.onsuccess=()=>{db.close();resolve(q.result);};q.onerror=()=>reject(q.error);
        };
      }));
    }
    await btn('文字').click();await page.mouse.click(100,140);
    await page.getByLabel('编辑画布文字').fill('采购任务');await page.keyboard.press('Control+Enter');
    await btn('文字').click();await page.getByRole('slider',{name:'文字字号'}).focus();await page.keyboard.press('Home');await page.keyboard.press('Escape');
    await open();
    await page.locator('.scope input').check();
    await page.getByLabel('选择助教附件').setInputFiles({name:'讲义.pdf',mimeType:'application/pdf',buffer:await makePdf(121)});
    await page.getByText('讲义.pdf · 2 页预览').waitFor();
    await send('总结附件');
    await btn('加入画板').click();await btn('已加入画板').waitFor();
    assert.equal(asks[0].board,undefined);
    await page.locator('.scope input').uncheck();
    assert.equal(asks[0].pages.length,2);assert(asks[0].canvasActions);assert(!JSON.stringify(asks[0]).includes('application/pdf'));
    const notes=(await all()).filter(i=>i.tool==='text');assert.equal(notes.length,2);assert.equal(notes[1].size,32);assert(notes[1].y>notes[0].y+32);
    assert.equal(await btn('移除附件').count(),0);proposal=sheet;await send('生成采购 Excel');await btn('下载 Excel').waitFor();assert.equal(asks.at(-1).pages,undefined);assert(!(await all()).some(i=>i.kind==='sheet'));
    const download=page.waitForEvent('download');await btn('下载 Excel').click();const file=await download;
    assert.equal(file.suggestedFilename(),'采购清单.xlsx');
    const zip=await JSZip.loadAsync(await readFile(await file.path()));
    const xml=await zip.file('xl/worksheets/sheet1.xml').async('string');assert.match(xml,/<v>3<\/v>/);assert.match(xml,/t="inlineStr".*?=1\+1/);assert(!xml.includes('<f>'));
    proposal={kind:'previous',place:true};await send('把刚才的表格加到画板');
    await btn('已加入画板').nth(2).waitFor();
    await page.waitForFunction(()=>new Promise(resolve=>{
      const db=indexedDB.open(window.personalDatabase());
      db.onsuccess=()=>{const req=db.result.transaction('strokes').objectStore('strokes').getAll();
        req.onsuccess=()=>{db.result.close();resolve(req.result.some(item=>item.kind==='sheet'));};};
    }));
    assert.deepEqual((await all()).find(i=>i.kind==='sheet').rows,rows);
    proposal=graph;await send('画一次函数并加入画板');
    await page.locator('img[alt="一次函数.png · 1"]').waitFor();
    await close();await btn('撤销').click();assert(!(await all()).some(i=>i.name==='一次函数.png'));
    await btn('重做').click();await page.locator('img[alt="一次函数.png · 1"]').waitFor();
    const importDoc=async name=>{
      await page.getByLabel('导入本机文件',{exact:true}).setInputFiles({name,mimeType:'application/pdf',buffer:await makePdf(5)});
      await btn('添加到当前画板').click();await btn('确认放置').click();
    };
    await importDoc('pdf202611.pdf');await page.locator('[aria-label="采购资料.pdf · 1"] > canvas').waitFor();
    assert.equal(names.at(-1).pages.length,2);
    await importDoc('新生通知.pdf');
    await open();await btn('历史对话').click();
    const chats=page.getByRole('list',{name:'历史对话列表'});
    await chats.getByRole('button',{name:/总结附件/,exact:false}).first().click();
    await page.getByText('生成采购 Excel',{exact:true}).waitFor();
    await close();
    await page.reload();await page.locator('.paper.ready').waitFor();
    assert.match(await page.getByRole('combobox').innerText(),/采购计划笔记/);
    await btn('文档').click();const menu=page.getByRole('menu',{name:'文档'});
    for(const name of ['采购资料.pdf','新生通知.pdf','采购清单.xlsx'])await menu.getByRole('menuitem',{name,exact:true}).waitFor();
    const backup=page.waitForEvent('download');await menu.getByRole('menuitem',{name:'导出整个画布'}).click();
    const payload=JSON.parse(await readFile(await (await backup).path(),'utf8'));
    assert.deepEqual(payload.strokes.find(i=>i.kind==='sheet').rows,rows);
    assert((await all()).some(i=>i.name==='采购资料.pdf' && i.pages.length===5 && i.original.startsWith('data:application/pdf')));
    const png=await page.evaluate(()=>{const c=document.createElement('canvas');c.width=180;c.height=120;return c.toDataURL().split(',')[1];});
    const photo={name:'IMG1231312.png',mimeType:'image/png',buffer:Buffer.from(png,'base64')};
    await page.keyboard.press('Escape');await open();
    await page.getByLabel('选择助教附件').setInputFiles(photo);await page.getByText('IMG1231312.png · 1 页预览').waitFor();
    proposal={kind:'text',place:true,text:'来自照片的笔记'};await send('把总结写到画板上');await btn('已加入画板').waitFor();
    assert.equal(asks.at(-1).pages.length,1);assert((await all()).some(i=>i.text==='来自照片的笔记'));
    await close();
    await importDoc('长讲义.pdf');
    await btn('文档').click();
    await page.getByRole('menuitem',{name:'长讲义.pdf',exact:true}).click();
    await open();
    proposal={kind:'text',place:true,text:'长 PDF 首屏的旁注'};
    await send('把旁注加到首屏');
    await btn('已加入画板').waitFor();
    const items=await all(),pdf=items.find(i=>i.name==='长讲义.pdf'),note=items.find(i=>i.text==='长 PDF 首屏的旁注');
    assert(note.y<pdf.y+pdf.pages[0].height*2,'Output stays near the PDF page in view');
    const box=await page.evaluate(({note,pdf})=>{
      const ctx=document.createElement('canvas').getContext('2d');
      ctx.font=note.size+'px '+getComputedStyle(document.documentElement).fontFamily;
      return [note.x+ctx.measureText(note.text).width,pdf.x];
    },{note,pdf});
    assert(note.x>pdf.x+pdf.pages[0].width || note.y>pdf.y+pdf.pages[0].height || box && box[0]<box[1], JSON.stringify({note,pdf:{x:pdf.x,y:pdf.y,page:pdf.pages[0]},box}));
    await close();
    await page.getByLabel('导入本机文件',{exact:true}).setInputFiles(photo);await btn('新建画板').click();
    await page.locator('img[alt="采购资料.png · 1"]').waitFor();
    assert.equal(names.at(-1).pages.length,1);
    await page.keyboard.press('Escape');
    await btn('设置').click();await btn('查看更新日志').click();await page.waitForURL('**/changes.html');
    assert.equal(await btn('搜索 · 询问画布助教').count(),0);
    const select=page.getByRole('combobox');await select.click();
    await page.getByRole('option',{name:'采购计划笔记',exact:true}).first().waitFor();
    await page.keyboard.press('Escape');
    await btn('助教历史对话').click();
    await btn('删除对话 总结附件').click();
    await btn('删除对话 总结附件').waitFor({state:'detached'});
    await page.getByRole('button',{name:/把总结写到画板上/}).first().waitFor();
    assert.equal(await btn('删除对话 总结附件').count(),0);
    await close();
    await page.reload();await page.locator('.paper.ready').waitFor();
    await btn('助教历史对话').click();
    await btn('删除对话 把总结写到画板上').waitFor();
    assert.equal(await btn('删除对话 总结附件').count(),0);
    assert.deepEqual(errors,[]);
    console.log(engine,'verified PDF sampling, text placement, chart, workbook, undo/redo, naming and reload');
  }finally{await browser.close();}
}
try{for(const engine of (process.env.WRITE_ENGINES || 'chromium,webkit').split(','))await exercise(engine);}
finally{await server.close();}
