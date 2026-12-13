import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { chromium, webkit } from 'playwright';
import { preview, enter } from '../fixtures/accounts.mjs';
import { PDFDocument, degrees, PDFName } from 'pdf-lib';
import { Document, Packer, Paragraph, Table, TableCell, TableRow } from 'docx';

const original=await PDFDocument.create();
const first=original.addPage([440,540]);
first.setCropBox(22,35,360,460);first.setRotation(degrees(90));
first.drawText('Local document',{x:60,y:100,size:25});
original.addPage([235,314]);
const source=Buffer.from(await original.save());
const word=await Packer.toBuffer(new Document({sections:[{children:[new Paragraph('Private Word paragraph 12345'),new Table({rows:[new TableRow({children:[new TableCell({children:[new Paragraph('Local table')]})]})]})]}]}));
const localCsp="default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data: https:; connect-src 'self'; frame-src 'self'; frame-ancestors 'self'; base-uri 'self'; form-action 'self'";
const server=process.env.WRITE_URL?null:await preview({build:{outDir:process.env.WRITE_BASE_DIST||'dist'},preview:{host:'127.0.0.1',port:0,headers:{'Content-Security-Policy':localCsp}}});
const url=process.env.WRITE_URL || 'http://127.0.0.1:'+server.httpServer.address().port+'/write/';
for(const name of (process.env.WRITE_ENGINES || 'chromium,webkit').split(',')){
  const browser=await ({chromium,webkit})[name].launch(name==='webkit' && process.env.WRITE_WEBKIT?{executablePath:process.env.WRITE_WEBKIT}:{});
  const ctx=await browser.newContext({locale:'zh-CN',viewport:{width:1024,height:768},acceptDownloads:true});
  const page=await ctx.newPage();page.setDefaultTimeout(30000);
  const forbidden=[],errors=[];
  ctx.on('request',req=>{if(!['GET','HEAD'].includes(req.method()) || (/^https?:/.test(req.url()) && !req.url().startsWith(new URL(url).origin+'/')))forbidden.push(req);});
  page.on('pageerror',e=>errors.push(e.message));
  page.on('console',m=>{if(m.type()==='error')console.error('console',m.text().slice(0,220));});
  try {
    await enter(page,url);await page.locator('.paper.ready').waitFor();
    const button=label=>page.getByRole('button',{name:label,exact:true});
    const item=label=>page.getByRole('menuitem',{name:label,exact:true});
    if(!process.env.WRITE_URL){
      await page.waitForFunction(()=>!!navigator.serviceWorker.controller,null,{timeout:45000});
      // The first install caches the shell. PDF, Office and export modules are optional.
    const ready=await page.evaluate(()=>new Promise(resolve=>{
      const {port1,port2}=new MessageChannel();
      const timeout=setTimeout(()=>{port1.close();resolve('timeout');},45000);
      port1.onmessage=({data})=>{clearTimeout(timeout);port1.close();resolve(data);};
      navigator.serviceWorker.controller.postMessage({offline:'full'},[port2]);
    }));
    assert.equal(ready,'full','Complete the offline pack before disconnecting');
    await ctx.setOffline(true);
    }
    async function importFile(filename,mimeType,buffer){
      await button('文档').click();
      const picker=page.waitForEvent('filechooser');
      await item('导入本机文件').click();
      await (await picker).setFiles({name:filename,mimeType,buffer});
      if(mimeType.startsWith('image/') || mimeType==='application/pdf')await confirmPlacement();
      try{await page.waitForFunction(n=>[...document.querySelectorAll('.document-page')].some(img=>img.alt===n+' · 1' && img.naturalWidth || img.getAttribute('aria-label')===n+' · 1' && img.hasAttribute('data-ready')),filename);}
      catch(e){throw Error('导入 '+filename+' failed: '+await page.locator('.notice').allTextContents(),{cause:e});}
    }
    async function readDownload(label){
      const event=page.waitForEvent('download');
      await item(label).click();
      const d=await event;
      assert.equal(await d.failure(),null);
      if(label==='导出整个画布')assert.match(d.suggestedFilename(),/\.mileswrite$/);
      return readFile(await d.path());
    }
    async function confirmPlacement(){
      await button('添加到当前画板').click();await button('确认放置').click();
    }
    async function pasteFile(name,type,bytes,{keyboard=false}={}) {
      const payload={name,type,bytes:bytes.toString('base64'),keyboard};
      const dispatch=({name,type,bytes,keyboard})=>{
        const send=()=>{
          const transfer=new DataTransfer();
          transfer.setData('text/uri-list','https://example.invalid/'+name);
          transfer.items.add(new File(['preview'],'extra.txt',{type:'text/plain'}));
          transfer.items.add(new File(['invalid'],'unrelated.pdf',{type:'application/pdf'}));
          transfer.items.add(new File([Uint8Array.from(atob(bytes),c=>c.charCodeAt(0))],name,{type}));
          const event=new Event('paste',{bubbles:true,cancelable:true});
          Object.defineProperty(event,'clipboardData',{value:transfer});
          const target=keyboard?document.activeElement:document.querySelector('.paper');
          return (!keyboard || target.matches('.clipboard-target')) && !target.dispatchEvent(event);
        };
        if(!keyboard)return send();
        document.activeElement?.blur();
        window.addEventListener('keydown',function paste(e){
          if(e.key.toLowerCase()!=='v')return;
          window.removeEventListener('keydown',paste);
          e.preventDefault();
          window.filePasteConsumed=send();
        });
      };
      let consumed=await page.evaluate(dispatch,payload);
      if(keyboard){
        await page.keyboard.press('Control+v');
        consumed=await page.evaluate(()=>window.filePasteConsumed);
      }
      assert(consumed);await confirmPlacement();
      await page.waitForFunction(n=>[...document.querySelectorAll('.document-page')].some(img=>img.alt===n+' · 1' && img.naturalWidth || img.getAttribute('aria-label')===n+' · 1' && img.hasAttribute('data-ready')),name);
    }
    await pasteFile('local.pdf','application/pdf',source);
    const paper=page.locator('.document-page').first(),rect=await paper.boundingBox();
    assert.equal(Math.round(rect.width),460);
    await page.mouse.move(rect.x+65,rect.y+55);await page.mouse.down();await page.mouse.move(rect.x+165,rect.y+55,{steps:10});await page.mouse.up();
    await page.mouse.move(rect.x+508,rect.y+55);await page.mouse.down();await page.mouse.move(rect.x+570,rect.y+55,{steps:5});await page.mouse.up();
    await button('文档').click();
    const annotated=await readDownload('导出批注 PDF');
    const pdf=await PDFDocument.load(annotated);
    assert.equal(pdf.getPages().length,2);
    assert.equal(pdf.getPage(0).getRotation().angle,90);
    assert.deepEqual(pdf.getPage(0).getCropBox(),first.getCropBox());
    assert(pdf.getPage(0).node.Resources().lookup(PDFName.of('Font')).keys().length);
    assert.equal(pdf.getPage(0).node.Resources().lookup(PDFName.of('XObject')).keys().length,1);
    assert(!pdf.getPage(1).node.Resources()?.get(PDFName.of('XObject')));
    assert.equal(await page.getByRole('menuitem',{name:/导出整个画布为/}).count(),0);
    const firstBoard=JSON.parse(await readDownload('导出整个画布'));
    assert.deepEqual(Buffer.from(firstBoard.strokes.find(s=>s.kind==='pdf').original.split(',')[1],'base64'),source);
    await button('文档').click();
    assert.equal(await item('粘贴 PDF').count(),0);
    await page.keyboard.press('Escape');
    const rejected=await page.locator('.paper').evaluate(el=>{
      const dt=new DataTransfer();dt.setData('text/uri-list','https://example.invalid/private.pdf');
      const e=new Event('paste',{bubbles:true,cancelable:true});Object.defineProperty(e,'clipboardData',{value:dt});
      return !el.dispatchEvent(e);
    });
    assert(rejected);
    await page.getByRole('status').filter({hasText:'没有可读取的文件'}).waitFor();
    await pasteFile('roundtrip.pdf','',annotated,{keyboard:true});
    async function pixels(filename){
      return page.locator('[aria-label="'+filename+' · 1"] > canvas').evaluate(img=>{
        const c=document.createElement('canvas');c.width=460;c.height=360;const ctx=c.getContext('2d');ctx.drawImage(img,0,0,460,360);
        const d=ctx.getImageData(0,0,460,360).data;
        const dark=(x,y)=>Math.min(...d.slice((y*460+x)*4,(y*460+x)*4+3))<205;
        let mark=0;for(let x=82;x<143;x++)for(let y=51;y<59;y++)mark+=dark(x,y);
        return mark;
      });
    }
    assert(await pixels('roundtrip.pdf')>60,'rotated annotation should match screen coordinates');
    await importFile('local.docx','application/vnd.openxmlformats-officedocument.wordprocessingml.document',word);
    assert(await pixelsAnywhere()>40,'Word rendering should include text');
    async function pixelsAnywhere(){
      return page.locator('img[alt="local.docx · 1"]').evaluate(img=>{
        const c=document.createElement('canvas');c.width=img.naturalWidth;c.height=img.naturalHeight;
        const ctx=c.getContext('2d');ctx.drawImage(img,0,0);const d=ctx.getImageData(0,0,c.width,c.height).data;
        let n=0;for(let i=0;i<d.length;i+=4)if(d[i]<160)n++;return n;
      });
    }
    await importFile('memo.txt','text/plain',Buffer.from('画布上的文字'));
    const photo=await page.evaluate(()=>{const c=document.createElement('canvas');c.width=c.height=90;const g=c.getContext('2d');g.fillStyle='red';g.fillRect(0,0,90,90);return c.toDataURL().split(',')[1];});
    await importFile('photo.png','image/png',Buffer.from(photo,'base64'));
    await page.waitForFunction(()=>document.querySelector('.saved').textContent==='已存本机');
    await page.reload();await page.locator('.paper.ready').waitFor();
    await button('文档').click();
    const library=page.getByRole('group',{name:'已导入的文档'});
    assert.equal(await library.getByRole('menuitem').count(),5);
    async function centered(alt){
      await page.waitForFunction(name=>{
        const el=Array.from(document.querySelectorAll('.document-page')).find(img=>(img.alt??img.getAttribute('aria-label'))===name);
        if(!el)return false;
        const r=el.getBoundingClientRect();
        return Math.abs(r.x+r.width/2-innerWidth/2)<1 && Math.abs(r.y+r.height/2-innerHeight/2)<1;
      },alt,{timeout:4500}).catch(async error=>{
        const visible=await page.locator('.document-page').evaluateAll(imgs=>imgs.map(img=>[img.alt??img.getAttribute('aria-label'),img.getBoundingClientRect().toJSON()]));
        throw Error('Page should be centered: '+alt+' '+JSON.stringify(visible),{cause:error});
      });
    }
    for(const file of ['local.docx','memo.txt','photo.png']){
      await item(file).click();await centered(file+' · 1');
      if(file!=='photo.png')await button('文档').click();
    }
    await button('文档').click();await item('local.pdf').click();await centered('local.pdf · 1');
    const badge=page.locator('.page-badge');
    assert.equal((await badge.innerText()).replace(/\s/g,''),'1/2');
    const b=await badge.boundingBox(),x=b.x+b.width/2,y=b.y+b.height/2;
    await page.mouse.move(x,y);await page.mouse.down();await page.mouse.move(x,y-48,{steps:5});await page.mouse.up();
    await centered('local.pdf · 2');
    await page.mouse.move(x,y);await page.mouse.down();await page.mouse.move(x,y+32,{steps:5});await page.mouse.up();
    await centered('local.pdf · 1');
    await badge.focus();await badge.press('End');
    await centered('local.pdf · 2');
    assert.equal((await badge.innerText()).replace(/\s/g,''),'2/2');
    await badge.click();const rail=page.getByRole('slider',{name:'选择 PDF 页码'});
    const capsule=page.locator('.page-rail');
    const surfaces=[rail,capsule];
    if(await badge.evaluate(el=>el.hasAttribute('data-glass-ready'))){
      surfaces.push(page.locator('.page-rail[data-glass-ready] > .glass-surface'));
    }
    const badgeBox=await badge.boundingBox();
    for(const surface of surfaces){
      await surface.waitFor({state:'visible'});
      const box=await surface.boundingBox();
      assert(Math.abs(box.x+box.width/2-(badgeBox.x+badgeBox.width/2))<=1,'PDF slider, glass and badge share a centerline');
    }
    await rail.focus();await rail.press('Home');await centered('local.pdf · 1');
    await page.mouse.move(450,330);await page.mouse.wheel(0,2300);
    await badge.waitFor({state:'hidden'});
    await button('文字').click();await page.mouse.click(140,180);
    const editor=page.getByRole('textbox',{name:'编辑画布文字'});
    await editor.fill('可继续编辑的文字');await editor.press('Control+Enter');
    await page.mouse.move(320,300);await page.keyboard.down('Control');await page.mouse.wheel(0,-30);await page.keyboard.up('Control');
    await page.waitForFunction(()=>document.querySelector('main').style.getPropertyValue('--grid')!=='24px');
    await button('文档').click();
    const boardBytes=await readDownload('导出整个画布'),backup=JSON.parse(boardBytes);
    assert.equal(backup.version,4);
    for(const doc of backup.strokes.filter(s=>s.kind==='pdf')){
      assert(doc.original.startsWith('data:application/pdf;base64,'));
      assert(doc.pages.every(p=>p.pdfMatrix.length===6 && p.image===undefined));
    }
    assert.equal(backup.strokes.filter(s=>s.tool==='document').length,5);
    assert(backup.strokes.some(s=>s.tool==='pencil') && backup.strokes.some(s=>s.text==='可继续编辑的文字'));
    // A separate context has fresh IndexedDB, localStorage, Cache Storage and service workers.
    const fresh=await browser.newContext({locale:'zh-CN',viewport:page.viewportSize(),acceptDownloads:true});
    try{
      const restored=await fresh.newPage();
      restored.on('pageerror',err=>errors.push(err.message));
      await enter(restored,url);await restored.locator('.paper.ready').waitFor();
      const docButton=restored.getByRole('button',{name:'文档',exact:true});
      const menuItem=label=>restored.getByRole('menuitem',{name:label,exact:true});
      const exportBoard=async()=>{
        await docButton.click();
        const download=restored.waitForEvent('download');await menuItem('导出整个画布').click();
        return JSON.parse(await readFile(await (await download).path()));
      };
      assert.equal((await exportBoard()).strokes.length,0);
      await docButton.click();
      const chooser=restored.waitForEvent('filechooser');await menuItem('导入本机文件').click();
      await (await chooser).setFiles({name:'画板.mileswrite',mimeType:'application/json',buffer:boardBytes});
      await restored.getByRole('status').filter({hasText:'已恢复画板'}).waitFor();
      assert.deepEqual(await exportBoard(),backup);
      await restored.reload();await restored.locator('.paper.ready').waitFor();
      assert.deepEqual(await exportBoard(),backup);
      const t=backup.strokes.find(s=>s.tool==='text'),cam=backup.view.camera;
      await restored.mouse.click((t.x-cam.x)*cam.zoom+6,(t.y-cam.y)*cam.zoom+6);
      const edit=restored.getByRole('textbox',{name:'编辑画布文字'});assert.equal(await edit.inputValue(),t.text);
      await edit.fill('恢复后修改');await edit.press('Control+Enter');
      assert((await exportBoard()).strokes.some(s=>s.id===t.id && s.text==='恢复后修改'));
      await restored.getByRole('button',{name:'撤销',exact:true}).click();
      assert.deepEqual(await exportBoard(),backup);
      const bad={...backup,view:{...backup.view,camera:{x:0,y:0,zoom:0}}};
      await restored.locator('input[aria-label="导入本机文件"]').setInputFiles({name:'bad.mileswrite',mimeType:'application/json',buffer:Buffer.from(JSON.stringify(bad))});
      await restored.getByRole('status').filter({hasText:'设置无效'}).waitFor();
      assert.deepEqual(await exportBoard(),backup);
    }finally{await fresh.close();}
    const savedPdf=backup.strokes.find(s=>s.kind==='pdf');
    const copy={...savedPdf,id:'local-doc-restore',name:'Legacy.pdf',
      pages:savedPdf.pages.map(p=>({...p,image:'data:image/png;base64,'+photo}))};
    await page.locator('input[aria-label="导入本机文件"]').setInputFiles({name:'restore.mileswrite',mimeType:'application/json',buffer:Buffer.from(JSON.stringify({format:'miles-write',version:3,strokes:[copy]}))});
    await page.getByRole('status').filter({hasText:'已导入 1 个对象'}).waitFor();
    await button('文档').click();
    assert.equal(await page.getByLabel('选择原 PDF').locator('option').count(),3);
    await item('Legacy.pdf').click();await centered('Legacy.pdf · 1');
    assert.equal(await page.locator('img[alt="Legacy.pdf · 1"]').getAttribute('src'),'data:image/png;base64,'+photo);
    // Give every page a distinct raster width, so the test observes exactly which pages were painted.
    const book=await PDFDocument.create();
    for(let i=0;i<120;i++){
      const sheet=book.addPage([401+i,700]);
      sheet.drawText('Page '+(i+1),{x:30,y:50,size:24});
    }
    await page.evaluate(()=>{
      window.pdfPaints=[];
      const encode=HTMLCanvasElement.prototype.toBlob;
      HTMLCanvasElement.prototype.toBlob=function(cb,mime,...rest){
        if(mime==='image/jpeg' && this.height===1400)window.pdfPaints.push(this.width);
        return encode.call(this,cb,mime,...rest);
      };
    });
    await page.locator('input[aria-label="导入本机文件"]').setInputFiles({name:'Geometry.pdf',mimeType:'application/pdf',buffer:Buffer.from(await book.save())});
    await button('添加到当前画板').waitFor();
    assert.deepEqual(await page.evaluate(()=>window.pdfPaints),[],'import only reads page geometry');
    await confirmPlacement();
    const loaded=n=>page.waitForFunction(n=>document.querySelector('[aria-label="Geometry.pdf · '+n+'"] > canvas'),n);
    const widths=()=>page.locator('.document-page > canvas').evaluateAll(pages=>pages.map(c=>c.width));
    await loaded(1);
    await loaded(2);
    const early=await widths();
    assert(early.length<=3 && early.includes(802),'only the first visible pages and neighbor are rasterized');
    await page.locator('.page-badge').press('End');
    await loaded(120);
    const painted=await widths();
    assert.deepEqual(await page.evaluate(()=>window.pdfPaints),[],'displaying PDF pages never JPEG encodes');
    assert(painted.includes(1040) && !painted.includes(920),'jump skips intervening pages offline');
    console.log(name,'120-page PDF painted widths before jump',early,'after jump',painted);
    assert.deepEqual(errors,[]);
    assert.deepEqual(forbidden.filter(req=>!req.failure()?.errorText.toLowerCase().includes('csp')).map(req=>[req.method(),req.url()]),[]);
    console.log(name+' offline documents, file centering, bidirectional PDF scrubbing, exports and reload passed');
  }finally{await browser.close();if(server && name===(process.env.WRITE_ENGINES || 'chromium,webkit').split(',').at(-1))await server.close();}
}
