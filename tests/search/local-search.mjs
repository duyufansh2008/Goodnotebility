import {chromium,webkit} from 'playwright';
import {preview,fixtureSession} from '../fixtures/accounts.mjs';
import assert from 'node:assert/strict';
import JSZip from 'jszip';
import {PDFDocument} from 'pdf-lib';

const server=await preview({preview:{host:'127.0.0.1',port:0},plugins:[{
  name:'recognition-worker-csp',configurePreviewServer(s){s.middlewares.use((req,res,next)=>{
    if(req.url.includes('/search-ocr-'))res.setHeader('Content-Security-Policy',"default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; connect-src 'self'; worker-src 'none'");
    next();
  });}
}]});
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/';
const wk=process.env.WK==='1';
const browser=await (wk?webkit:chromium).launch(wk?{executablePath:process.env.WRITE_WEBKIT}:{args:['--enable-unsafe-webgpu','--enable-unsafe-swiftshader']});
try{
  const page=await browser.newPage({locale:'zh-CN',viewport:{width:1170,height:768},reducedMotion:'reduce'});
  const errors=[],requests=[];
  page.on('pageerror',e=>{errors.push(e.message);console.error(e.message.slice(0,230));});
  page.on('console',m=>{if(m.type()==='error')console.log('Browser:',m.text().slice(0,220));});
  page.context().on('request',r=>requests.push([r.method(),r.url()]));
  page.setDefaultTimeout(18000);
  await fixtureSession(page,url);
  await page.goto(url+'open.html');
  const home=page.locator('.library');
  await home.waitFor();
  await page.evaluate(async()=>{await navigator.serviceWorker.ready;});
  await page.waitForFunction(()=>!!navigator.serviceWorker.controller);
  const doc=await PDFDocument.create();
  doc.addPage([300,240]);doc.addPage([300,240]).drawText('Mercury orbit',{x:15,y:130,size:18});
  const pdf='data:application/pdf;base64,'+Buffer.from(await doc.save()).toString('base64');
  async function zip(entries){
    const archive=new JSZip();
    for(const [key,value] of Object.entries(entries))archive.file(key,value);
    return 'data:application/octet-stream;base64,'+await archive.generateAsync({type:'base64'});
  }
  const word=await zip({'word/document.xml':'<w:document xmlns:w="urn:word"><w:p><w:t>Calorimetry</w:t></w:p></w:document>'});
  const slides=await zip({
    'ppt/presentation.xml':'<p:presentation xmlns:p="urn:p" xmlns:r="urn:r"><p:sldIdLst><p:sldId id="22" r:id="second"/><p:sldId id="21" r:id="first"/></p:sldIdLst></p:presentation>',
    'ppt/_rels/presentation.xml.rels':'<Relationships><Relationship Id="first" Target="slides/slide1.xml"/><Relationship Id="second" Target="/ppt/slides/slide2.xml"/></Relationships>',
    'ppt/slides/slide1.xml':'<slide><t>Constellations</t></slide>',
    'ppt/slides/slide2.xml':'<slide><t>Nebula</t></slide>'
  });
  const book=await zip({
    'META-INF/container.xml':'<container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>',
    'book.opf':'<package><metadata><title>Test</title></metadata><manifest><item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="chapter"/></spine></package>',
    'chapter.xhtml':'<html xmlns="http://www.w3.org/1999/xhtml"><body><p>Photosynthesis</p></body></html>'
  });
  await page.evaluate(async ({pdf,word,slides,book})=>{
    const request=indexedDB.open('miles-write-personal:fixture-person');
    const db=await new Promise(resolve=>request.onsuccess=()=>resolve(request.result));
    const tx=db.transaction(['boards','strokes'],'readwrite');
    const store=tx.objectStore('strokes');
    for(const [i,title] of ['课程随笔','Orbital mechanics','英语复习','画板练习'].entries())
      tx.objectStore('boards').put({uuid:'book'+i,title,manual:true},i+1);
    const add=(board,s)=>store.put(s,[board,s.id]);
    add(1,{id:'a',tool:'text',x:8900,y:3300,width:440,size:28,color:'#000000',text:'牛頓第二定律 模糊查询'});
    add(2,{id:'p',tool:'document',kind:'pdf',name:'notes.pdf',x:600,y:300,pages:[{width:300,height:240},{width:300,height:240}],original:pdf});
    const canvas=document.createElement('canvas');canvas.width=520;canvas.height=136;
    const ctx=canvas.getContext('2d');ctx.fillStyle='white';ctx.fillRect(0,0,520,136);ctx.fillStyle='black';ctx.font='50px sans-serif';ctx.fillText('Pencil Notes 2026',26,88);
    add(3,{id:'photo',tool:'document',kind:'image',name:'scan.png',x:0,y:100,pages:[{width:520,height:136,image:canvas.toDataURL()}]});
    for(const [kind,original] of [['word',word],['presentation',slides],['epub',book],['sheet',null]]){
      add(3,{id:kind,tool:'document',name:kind,kind,x:220,y:660,pages:Array(kind==='presentation'?2:1).fill({width:520,height:136,image:canvas.toDataURL()}),
        ...(original?{original}:{rows:[['Refraction','光学']]})});
    }
    const marks=[[[100,90],[100,145]],[[100,90],[138,90]],[[100,116],[130,116]],[[100,145],[138,145]],
      [[157,90],[157,145]],[[157,145],[196,145]],[[212,90],[212,145]],[[212,145],[250,145]],
      [[279,90],[260,100],[256,130],[268,145],[292,144],[304,135],[306,110],[294,90],[279,90]]];
    marks.forEach((pts,i)=>add(4,{id:'pen'+i,tool:'pencil',size:4,angle:0,
      points:pts.map(([x,y],j)=>({x,y,t:i*300+j*40,p:.8,alt:1.5,az:0,roll:0}))}));
    const han=[[[10,18],[11,62]],[[11,20],[68,18],[66,60]],[[11,57],[66,55]],[[39,1],[38,81]],
      [[95,6],[96,79]],[[96,7],[163,5],[161,78]],[[107,20],[151,19]],[[128,19],[128,62]],
      [[106,39],[149,38]],[[141,46],[147,52]],[[104,62],[154,60]],[[95,76],[161,74]]];
    han.forEach((pts,i)=>add(4,{id:'zh'+String(i).padStart(2,'0'),tool:'pencil',size:3.2,angle:0,
      points:pts.map(([x,y],j)=>({x:x+100,y:y+310,t:3500+i*250+j*40,p:.7,alt:1.5,az:0,roll:0}))}));
    await new Promise(resolve=>tx.oncomplete=resolve);
    db.close();
  },{pdf,word,slides,book});
  await page.reload();
  await home.locator('[data-board="4"]').waitFor();
  const screenshot=async name=>{if(process.env.SHOTS)await page.screenshot({path:'/tmp/write-search-'+name+'.png'});};
  await page.waitForFunction(()=>document.querySelector('.library .cover').getBoundingClientRect().top>document.querySelector('.library h1').getBoundingClientRect().bottom);
  await screenshot('library');
  await page.setViewportSize({width:390,height:675});
  await screenshot('phone');
  await home.locator('.find').click();
  const settings=page.locator('[data-section="search"]');
  await settings.waitFor();
  await screenshot('off');
  assert.equal(requests.filter(([,u])=>u.includes('/search-')).length,0,'No optional requests before opt-in');
  const toggle=settings.getByRole('switch');
  await toggle.click();
  await settings.locator('progress').waitFor();
  await screenshot('loading');
  const ready=async()=>{
    await settings.getByText(/索引已更新|未完整索引|无法准备|无法加载/).first().waitFor({timeout:75000});
    const label=await settings.innerText();
    console.log(label.split('\n').filter(s=>/索引已|未完整|无法/.test(s)));
    assert.match(label,/索引已更新/);
  };
  await ready();
  await screenshot('ready');
  await page.getByRole('button',{name:'返回主页'}).click();
  await page.setViewportSize({width:1170,height:768});
  await home.locator('.find').click();
  const input=page.locator('input[type=search]');
  const first=page.locator('.matches button').first();
  async function find(word){
    await input.fill(word);
    await first.waitFor();
    if(word==='Constellations')await first.filter({hasText:/第 2 页/}).waitFor();
    console.log(word,(await first.innerText()).split('\n').join(' '));
  }
  for(const word of ['Calorimetry','Constellations','Photosynthesis','Refraction'])await find(word);
  await find('牛顿');
  await find('牛顿第三定律');
  await find('Pencil Notes');
  await screenshot('results');
  await find('Mercury');
  await first.click();
  await page.locator('.search-mark').waitFor();
  await screenshot('highlight');
  await page.locator('.return-home').click();
  await home.waitFor();
  console.log('ink',await page.evaluate(async()=>{
    const req=indexedDB.open('miles-write-index:fixture-person');
    const db=await new Promise(resolve=>req.onsuccess=()=>resolve(req.result));
    const q=db.transaction('boards').objectStore('boards').get(4);
    const out=await new Promise(resolve=>q.onsuccess=()=>resolve(q.result.rows.map(r=>r.text)));
    db.close();return out;
  }));
  await home.locator('.find').click();
  await find('中国');
  await find('ELLO');
  await first.click();
  const highlight=page.locator('.search-mark');
  await highlight.waitFor();
  const box=await highlight.boundingBox();
  await page.getByRole('button',{name:'套索',exact:true}).click();
  const margin=12;
  const x=box.x-margin,y=box.y-margin,w=box.width+margin*2,h=box.height+margin*2;
  await page.mouse.move(x,y);await page.mouse.down();
  for(const [a,b] of [[x+w,y],[x+w,y+h],[x,y+h],[x,y]])await page.mouse.move(a,b,{steps:5});
  await page.mouse.up();
  await page.getByText('识别文字',{exact:true}).click();
  const transcript=page.locator('.transcript textarea');
  await transcript.waitFor();
  assert.equal(await transcript.inputValue(),'ELLO');
  await screenshot('lasso');
  await transcript.fill('HELLO corrected');
  await page.getByText('插入文字',{exact:true}).click();
  await page.locator('.return-home').click();
  await home.waitFor();
  await home.locator('.find').click();
  await find('corrected');
  await page.context().setOffline(true);
  await page.reload();
  await home.waitFor();
  await page.locator('.loading').waitFor({state:'hidden',timeout:40000});
  await home.locator('.find').click();
  await find('Pencil Notes');
  await page.context().setOffline(false);
  await home.getByRole('button',{name:'设置'}).click();
  await page.locator('.settings-navigation').getByText('搜索',{exact:true}).click();
  await toggle.click();
  await settings.getByRole('button',{name:'清除本机搜索索引',exact:true}).click();
  await settings.getByText('已清除本机搜索索引',{exact:true}).waitFor();
  await page.reload();
  await settings.getByRole('button',{name:'清除本机搜索索引',exact:true}).waitFor();
  assert.equal(await toggle.getAttribute('aria-checked'),'false');
  assert(!requests.some(([method,u])=>u.includes('Mercury')||method==='POST' && /api\/(ask|name|journal)/.test(u)));
  assert.deepEqual(errors,[]);
  console.log('Local search OK',wk?'WebKit':'Chromium');
}finally{await browser.close();await server.close();}
