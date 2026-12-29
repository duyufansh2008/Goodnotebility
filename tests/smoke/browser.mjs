import { checkPencil } from '../fixtures/pencil-regression.mjs';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { chromium, webkit } from 'playwright';
import { preview, enter } from '../fixtures/accounts.mjs';

// WebKitGTK's offline emulation can reject a reload before the service worker
// responds. Disconnect the local origin instead and prove the session API is down.
const includeHome=process.env.WRITE_CI_INCLUDE_HOME==='1';
if(includeHome && (process.env.WRITE_BROWSER || process.env.WRITE_ENGINES || process.env.WRITE_URL || process.env.WRITE_PUBLIC_URL)){
  throw Error('The combined CI check requires both engines and isolated origins');
}
let disconnected=false;
const server=process.env.WRITE_URL ? null : await preview({
  preview:{host:'127.0.0.1',port:0},
  plugins:[{name:'offline-origin',configurePreviewServer(server){
    server.middlewares.use((req,res,next)=>disconnected ? req.socket.destroy() : next());
  }}]
});
const url=process.env.WRITE_URL || 'http://127.0.0.1:'+server.httpServer.address().port+'/write/';
const engines=process.env.WRITE_BROWSER ? [process.env.WRITE_BROWSER] : ['chromium','webkit'];

async function test(name) {
  const start=performance.now();
  const browser=await ({chromium,webkit})[name].launch(name==='webkit' && process.env.WRITE_WEBKIT ? {executablePath:process.env.WRITE_WEBKIT} : {});
  const launched=performance.now();
  console.log(name,'launch elapsed ms',Math.round(launched-start));
  try{
    await smoke(name,browser);
    console.log(name,'smoke elapsed ms',Math.round(performance.now()-launched));
    if(includeHome){
      assert.equal(browser.contexts().length,0,'Smoke context not closed');
      const {checkHome}=await import('../ui/board-home.mjs');
      await checkHome(name,browser);
      assert.equal(browser.contexts().length,0,'Home context not closed');
    }
  }finally{await browser.close();}
}

async function smoke(name,browser){
  const ctx=await browser.newContext({locale:'zh-CN',viewport:{width:1024,height:768},acceptDownloads:true});
  const page=await ctx.newPage(); page.setDefaultTimeout(12000);
  const errors=[]; page.on('pageerror',e=>errors.push(e.message));
  const btn=label=>page.getByRole('button',{name:label,exact:true});
  const idle=()=>page.evaluate(()=>window.paperSettled());
  const px=(x,y)=>page.locator('canvas.paper').evaluate((c,[x,y])=>[...window.paperPixels(c).getImageData(x*c.width/c.clientWidth,y*c.height/c.clientHeight,1,1).data],[x,y]);
  const waitSaved=()=>page.waitForFunction(()=>document.querySelector('.saved')?.textContent==='已存本机');
  const rows=()=>page.evaluate(async()=> {
    const db=await new Promise(r=>{const q=indexedDB.open(window.personalDatabase());q.onsuccess=()=>r(q.result);});
    try{return await new Promise(r=>{const q=db.transaction('strokes').objectStore('strokes').getAll();q.onsuccess=()=>r(q.result);});}finally{db.close();}
  });
  const penEvent=async(type,props,coalesced=[],predicted=[])=>page.evaluate(({type,props,coalesced,predicted})=>{
    const c=document.querySelector('canvas.paper');
    // Synthetic pointers lack a native capture target. Use the same synthetic pen ID across a contact.
    if(!c.dataset.synthetic){const native=c.setPointerCapture.bind(c);c.setPointerCapture=id=>{if(id<100)native(id);};c.dataset.synthetic='1';}
    const make=(type,p,dt=0)=>{const e=new PointerEvent(type,{bubbles:true,pointerId:101,pointerType:'pen',pressure:.6,buttons:1,...p});
      Object.defineProperty(e,'timeStamp',{value:performance.now()+dt});return e;};
    const e=make(type,props);
    Object.defineProperty(e,'getCoalescedEvents',{value:()=>coalesced.map(p=>make(type,{...props,...p},-1))});
    Object.defineProperty(e,'getPredictedEvents',{value:()=>predicted.map(p=>make(type,{...props,...p},12))});c.dispatchEvent(e);
  },{type,props,coalesced,predicted});
  const pen=(type,x,y)=>penEvent(type,{clientX:x,clientY:y,...(type==='pointerup'?{buttons:0,pressure:0}:{})});
  const draw=async(x1,y1,x2,y2)=>{await pen('pointerdown',x1,y1);await pen('pointermove',x2,y2);await pen('pointerup',x2,y2);await idle();};
  try {
    console.log(name,'smoke: waiting for session, canvas and first local save');
    await enter(page,url);await page.locator('canvas.ready').waitFor();await waitSaved();
    assert.equal(await btn('铅笔').getAttribute('aria-pressed'),'true');
    await draw(155,150,365,150);assert.ok((await px(250,150))[3]>150);
    await btn('荧光笔').click(); await draw(200,210,350,210);
    const yellow=await px(230,210);assert.ok(yellow[0]>180 && yellow[3]>90 && yellow[3]<160);
    await pen('pointerdown',200,240);await pen('pointermove',350,240);
    await pen('pointermove',200,240);await idle();
    assert.ok(Math.abs((await px(260,240))[3]-yellow[3])<=2,'single highlighter pass stays translucent at overlap');
    await pen('pointerup',200,240);await idle();
    assert.ok(Math.abs((await px(260,240))[3]-yellow[3])<=2);
    await btn('橡皮').click();await draw(260,110,260,180);assert.equal((await px(260,150))[3],0);
    await btn('撤销').click();await idle();assert.ok((await px(260,150))[3]>150);
    await btn('重做').click();await idle();assert.equal((await px(260,150))[3],0);
    await waitSaved();await page.reload();await page.locator('canvas.ready').waitFor();await idle();
    assert.equal((await px(260,150))[3],0);assert.ok((await px(230,210))[3]>90);
    await btn('铅笔').click();const slider=page.getByRole('slider',{name:'铅笔粗细'});
    await slider.focus();await page.keyboard.press('End');assert.equal(await slider.inputValue(),'18');
    await penEvent('pointermove',{clientX:480,clientY:270,buttons:0,pressure:0});
    assert.equal(await page.locator('.tip-outline').isVisible(),true);
    await penEvent('pointerdown',{clientX:410,clientY:320,pressure:.08,altitudeAngle:.3,azimuthAngle:.8,twist:40});
    await penEvent('pointerdown',{pointerType:'touch',pointerId:221,clientX:310,clientY:440});
    await penEvent('pointerdown',{pointerType:'touch',pointerId:222,clientX:450,clientY:440});
    await penEvent('pointermove',{pointerType:'touch',pointerId:222,clientX:660,clientY:440});
    assert.equal(await page.locator('main').evaluate(el=>el.style.getPropertyValue('--grid')),'24px','palm must not move paper during ink');
    await penEvent('pointerup',{pointerType:'touch',pointerId:221,clientX:310,clientY:440});
    await penEvent('pointerup',{pointerType:'touch',pointerId:222,clientX:660,clientY:440});
    await penEvent('pointermove',{clientX:470,clientY:320,pressure:.9,altitudeAngle:.3,azimuthAngle:.8,twist:40},
      [{clientX:443,clientY:330,pressure:.5}],[{clientX:510,clientY:320}]);
    await idle();assert.ok((await px(470,320))[3]>0,'confirmed ink must reach the tip');
    assert.equal((await px(510,320))[3],0,'a long prediction must be clipped');
    await page.waitForTimeout(60);await idle();
    assert.equal((await px(490,320))[3],0,'holding still must retire the prediction');
    await penEvent('pointerup',{clientX:471,clientY:319,pressure:0,buttons:0});await idle();await waitSaved();
    assert.equal((await px(510,320))[3],0,'prediction must be replaced');
    const storedPen=(await rows()).find(s=>s.points.some(p=>p.x===410));
    assert.ok(storedPen.points.some(p=>p.x===443));assert.ok(!storedPen.points.some(p=>p.x===510));
    assert.ok(storedPen.points.at(0).p<.1 && storedPen.points.some(p=>p.p>.8));
    assert.ok(Math.abs(storedPen.points[0].roll-40*Math.PI/180)<.001);
    await checkPencil(page,rows);
    const touch=(type,id,x,y)=>penEvent(type,{pointerType:'touch',pointerId:id,clientX:x,clientY:y});
    const before=(await rows()).length;
    await page.waitForTimeout(250);
    await touch('pointerdown',201,310,420);await touch('pointermove',201,340,440);
    await touch('pointerdown',202,450,420);await touch('pointermove',202,570,420);
    // Navigation is presented on the next compositor frame.
    await page.waitForFunction(()=>parseFloat(document.querySelector('main').style.getPropertyValue('--grid'))>36,null,{timeout:1500});
    await touch('pointerup',201,340,440);await touch('pointerup',202,570,420);
    assert.equal((await rows()).length,before);
    await btn('文档').click();
    // The menu item can have a stable box while the opening spring still clips it.
    const panel=page.locator('#file-panel:not([inert]):is([data-landed="true"],[data-fallback])');
    await panel.waitFor();
    const exportBoard=panel.getByRole('menuitem',{name:'导出整个画布',exact:true});
    const [downloaded]=await Promise.all([
      page.waitForEvent('download'),
      exportBoard.click().then(()=>console.log(name,'board export clicked'))
    ]);
    assert.equal(await downloaded.failure(),null);
    const backup=JSON.parse(await readFile(await downloaded.path(),'utf8'));assert.equal(backup.strokes.length,before);
    const unique={...backup.strokes[0],id:'999999999999999-import-test'};
    await page.locator('input[aria-label="导入本机文件"]').setInputFiles({name:'copy.mileswrite',mimeType:'application/json',buffer:Buffer.from(JSON.stringify({...backup,strokes:[...backup.strokes,unique]}))});
    await page.getByRole('status').filter({hasText:'已导入 1 个对象'}).waitFor();await waitSaved();assert.equal((await rows()).length,before+1);
    await page.locator('input[aria-label="导入本机文件"]').setInputFiles({name:'bad.json',mimeType:'application/json',buffer:Buffer.from('{"format":"bad"}')});
    await page.getByRole('status').filter({hasText:'文件格式不受支持'}).waitFor();assert.equal((await rows()).length,before+1);
    await page.waitForFunction(()=>navigator.serviceWorker.controller?.scriptURL===new URL(document.querySelector('meta[name="write-worker"]').content,document.baseURI).href);
    console.log(name,'smoke: disconnecting origin and testing offline reload');
    if(server && name==='webkit')disconnected=true;
    else await ctx.setOffline(true);
    assert.equal(await page.evaluate(()=>fetch('./api/session',{cache:'no-store'}).then(()=>true,()=>false)),false);
    await page.reload();await page.locator('canvas.ready').waitFor();assert.equal((await rows()).length,before+1);
    await btn('铅笔').click();await draw(330,380,390,380);await waitSaved();assert.equal((await rows()).length,before+2);
    await ctx.setOffline(false);
    assert.deepEqual(errors,[]);
    console.log(name,browser.version(),'PASS: tools, persistence, undo/redo, synthetic pressure/roll/hover, coalescing/prediction, barrel shadow, 64 rapid strokes, touch/pen deduplication, touch navigation, backup import/export, offline reload and editing');
  } finally {disconnected=false;await ctx.close();}
}
try {for(const name of engines)await test(name);} finally {if(server) await server.close();}
