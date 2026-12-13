import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {chromium,webkit} from 'playwright';
import JSZip from 'jszip';
import {preview,enter} from '../fixtures/accounts.mjs';

const server=await preview({preview:{host:'127.0.0.1',port:0}});
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/';
const frame=(event,value)=>'event: '+event+'\ndata: '+JSON.stringify(value)+'\n\n';
const sheet={kind:'sheet',place:true,title:'采购',rows:[['项目','数量'],['纸张',3],['墨水',8]]};
const note={kind:'text',place:true,text:'整理采购需求'};
async function run(name){
  const browser=await ({chromium,webkit})[name].launch(name==='webkit' && process.env.WRITE_WEBKIT?{executablePath:process.env.WRITE_WEBKIT}:{});
  try{
    const ctx=await browser.newContext({locale:'zh-CN',viewport:{width:840,height:640},serviceWorkers:'block'}),p=await ctx.newPage();
    const errors=[];p.on('pageerror',e=>errors.push(e.message));p.setDefaultTimeout(10000);
    let output=note;
    await ctx.route('**/write/api/name',r=>r.fulfill({json:{board:'采购',file:'',summary:'采购'}}));
    await ctx.route('**/write/api/ask',r=>r.fulfill({contentType:'text/event-stream',body:frame('delta',output.title||output.text)+frame('proposal',output)+frame('done',null)}));
    await enter(p,url);await p.locator('.paper.ready').waitFor();
    const btn=n=>p.getByRole('button',{name:n,exact:true});
    async function add(o){
      output=o;await btn('搜索 · 询问画布助教').click();
      const q=p.getByLabel('向画布助教提问');await q.fill('请加入画板');await q.press('Enter');
      await btn('已加入画板').waitFor();await btn('关闭画布助教').click();await p.locator('.assistant-frame').waitFor({state:'hidden'});
    }
    async function stored(tab=p){
      return tab.evaluate(()=>new Promise((resolve,reject)=>{
        const r=indexedDB.open(window.personalDatabase());r.onsuccess=()=>{const db=r.result,q=db.transaction('strokes').objectStore('strokes').getAll();q.onsuccess=()=>{db.close();resolve(q.result);};q.onerror=()=>reject(q.error);};
      }));
    }
    async function saved(){await p.waitForFunction(()=>document.querySelector('.saved').textContent==='已存本机');}
    const noteIn=async()=>{await saved();return (await stored()).find(s=>s.tool==='text');};
    const sheetIn=async()=>{await saved();return (await stored()).find(s=>s.kind==='sheet');};
    await add(note);await btn('编辑文字块').click();const editor=p.getByLabel('编辑画布文字');
    await editor.fill('第二版采购笔记');await editor.press('Control+Enter');
    const before=await noteIn();assert.equal(before.text,'第二版采购笔记');
    await btn('编辑文字块').click();await editor.fill('不保存的草稿');await editor.press('Escape');assert.equal((await noteIn()).text,before.text);
    await btn('放大所选块').click();assert((await noteIn()).size>before.size);
    await btn('撤销').click();assert.equal((await noteIn()).size,before.size);
    await btn('重做').click();const larger=await noteIn();assert(larger.width>before.width);
    const handle=p.getByRole('button',{name:/拖动缩放/}),r=await handle.boundingBox();
    await p.mouse.move(r.x+r.width/2,r.y+r.height/2);await p.mouse.down();await p.mouse.move(r.x+r.width/2+50,r.y+r.height/2+15,{steps:5});await p.mouse.up();
    const resized=await noteIn();assert(resized.size>larger.size);await btn('撤销').click();assert.equal((await noteIn()).size,larger.size);
    await btn('删除所选块').click();assert.equal(await noteIn(),undefined);await btn('撤销').click();assert.equal((await noteIn()).text,before.text);

    await add(sheet);
    const img=p.locator('img[alt="采购.xlsx · 1"]');
    const rect=await img.boundingBox();await p.mouse.click(rect.x+rect.width*.75,rect.y+rect.height*.50);
    const number=p.getByRole('textbox',{name:'编辑第 2 行第 2 列',exact:true});
    await number.fill('47');await number.press('Enter');assert.equal((await sheetIn()).rows[1][1],47);
    await btn('放大所选块').click();const width=(await sheetIn()).pages[0].width;assert(width>176);
    await btn('在当前行下方插入一行').click();const newCell=p.getByRole('textbox',{name:'编辑第 3 行第 1 列',exact:true});
    await newCell.fill('0012');await newCell.press('Tab');let next=p.getByRole('textbox',{name:'编辑第 3 行第 2 列',exact:true});
    await next.fill('19.5');await next.press('Enter');
    assert.deepEqual((await sheetIn()).rows[2],['0012',19.5]);
    await btn('删除当前行').click();assert.equal((await sheetIn()).rows.length,3);await btn('撤销').click();assert.equal((await sheetIn()).rows.length,4);
    await btn('编辑单元格').click();const editingCell=p.locator('.cell textarea');
    await editingCell.fill('撤销这次输入');await editingCell.press('Escape');assert(!(await sheetIn()).rows.flat().includes('撤销这次输入'));
    await btn('删除所选块').click();assert.equal(await sheetIn(),undefined);await btn('撤销').click();assert.equal((await sheetIn()).pages[0].width,width);
    await p.reload();await p.locator('.paper.ready').waitFor();await btn('选择对象').click();
    assert.equal(await p.locator('.paper').evaluate(el=>el===document.activeElement),true);
    await p.keyboard.press('ArrowLeft');await btn('编辑单元格').waitFor();await p.keyboard.press('Enter');await p.locator('.cell textarea').waitFor();
    await p.locator('.cell textarea').press('Escape');await p.keyboard.press('Delete');assert.equal(await sheetIn(),undefined);await btn('撤销').click();
    await btn('文档').click();const menu=p.getByRole('menu',{name:'文档'}),download=p.waitForEvent('download');
    await menu.getByRole('menuitem',{name:'下载 采购.xlsx'}).click();const excel=await download;
    const xml=await (await JSZip.loadAsync(await readFile(await excel.path()))).file('xl/worksheets/sheet1.xml').async('string');
    assert.match(xml,/<v>47<\/v>/);assert.match(xml,/<v>19\.5<\/v>/);assert.match(xml,/>0012<\/t>/);
    const backup=p.waitForEvent('download');await menu.getByRole('menuitem',{name:'导出整个画布'}).click();const blob=await readFile(await (await backup).path());
    const board=JSON.parse(blob);assert.deepEqual(board.strokes.find(i=>i.kind==='sheet').rows[2],['0012',19.5]);
    // The exporting tab and a pre-existing second tab must paint a remote resize even when the text itself is identical.
    const other=await ctx.newPage();await other.goto(url+'open.html');await other.locator('.library [data-board]').first().click();await other.locator('.paper.ready').waitFor();
    await other.getByRole('button',{name:'选择对象',exact:true}).click();await other.keyboard.press('ArrowRight');
    const bounds=other.locator('.block-outline');await bounds.waitFor();
    const initialWidth=(await bounds.boundingBox()).width;
    await btn('选择对象').click();await p.keyboard.press('ArrowRight');await btn('放大所选块').click();
    await other.waitForFunction(w=>document.querySelector('.block-outline').getBoundingClientRect().width>w+1,initialWidth);
    await other.close();
    // Restore a board that uses the original text, rows and page-image schema in a fresh local notebook.
    const restored=await browser.newContext({locale:'zh-CN',serviceWorkers:'block'}),tab=await restored.newPage();
    await enter(tab,url);await tab.locator('.paper.ready').waitFor();
    await tab.getByLabel('导入本机文件',{exact:true}).setInputFiles({name:'existing.mileswrite',mimeType:'application/json',buffer:blob});
    await tab.getByText(/已恢复画板/).first().waitFor({state:'attached'});
    await tab.getByRole('button',{name:'选择对象',exact:true}).click();await tab.keyboard.press('ArrowLeft');
    await tab.getByRole('button',{name:'编辑单元格',exact:true}).click();await tab.locator('.cell textarea').fill('已恢复');
    await tab.locator('.cell textarea').press('Enter');
    await tab.waitForFunction(()=>document.querySelector('.saved').textContent==='已存本机');
    assert.equal((await stored(tab)).find(s=>s.kind==='sheet').rows[0][0],'已恢复');await restored.close();
    assert.deepEqual(errors,[]);console.log(name,'passed text and sheet selection, edits, resizing, delete, undo/redo, reload, XLSX and canvas export');
  }finally{await browser.close();}
}
try{for(const engine of (process.env.WRITE_ENGINES||'chromium,webkit').split(','))await run(engine);}finally{await server.close();}
