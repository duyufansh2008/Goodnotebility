import assert from 'node:assert/strict';
import {chromium, devices, webkit} from 'playwright';
import {enter, preview} from '../fixtures/accounts.mjs';

const server=await preview({preview:{host:'127.0.0.1',port:0}});
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/';

// Model a compositor exposing the preceding frame at the *current* canvas size.
// If a button and a menu share that canvas, an opaque button can pass a centre
// pixel test even while the menu's bottom half is missing.
function delaySnapshots(fromStartup){
  window.delayGlassSnapshot=fromStartup;
  const previous=new WeakMap();
  const transfer=OffscreenCanvas.prototype.transferToImageBitmap;
  OffscreenCanvas.prototype.transferToImageBitmap=function(){
    const image=transfer.call(this);
    if(!window.delayGlassSnapshot || !this.getContext('webgpu'))return image;
    const last=previous.get(this);
    previous.set(this,image);
    const copy=new OffscreenCanvas(this.width,this.height);
    copy.getContext('2d').drawImage(last || image,0,0,copy.width,copy.height);
    last?.close();
    return transfer.call(copy);
  };
}

async function checkEdges(page){
  const trigger=page.getByRole('combobox');
  await trigger.tap();
  await page.waitForFunction(()=>{
    const menu=document.querySelector('[data-glass-popup][data-open]');
    const shadow=menu?.querySelector('[data-glass-card-shadow]');
    if(!shadow || Number(shadow.style.opacity)<.99 || menu.querySelector('canvas').style.clipPath)return false;
    const m=menu.getBoundingClientRect(),s=shadow.getBoundingClientRect();
    return Math.abs(m.bottom-s.bottom)<1 && Math.abs(m.top-s.top)<1 &&
      [...menu.querySelectorAll('[role=listbox],[role=option]')].every(el=>Number(getComputedStyle(el).opacity)>.99);
  }, undefined, {timeout:60000});
  const frames=await page.evaluate(async()=>{
    const trigger=document.querySelector('.board-select button'),menu=document.querySelector('[data-glass-popup]');
    const probe=document.createElement('canvas');probe.width=probe.height=1;
    const ctx=probe.getContext('2d',{willReadFrequently:true});
    const read=(canvas,x,y)=>{
      const r=canvas.getBoundingClientRect();
      ctx.clearRect(0,0,1,1);
      ctx.drawImage(canvas,Math.floor((x-r.x)*canvas.width/r.width),Math.floor((y-r.y)*canvas.height/r.height),1,1,0,0,1,1);
      return ctx.getImageData(0,0,1,1).data[3];
    };
    const frames=[];
    for(let i=0;i<6;i++){
      await new Promise(requestAnimationFrame);
      const a=trigger.getBoundingClientRect(),m=menu.getBoundingClientRect(),x=a.x+a.width/2;
      const ac=trigger.querySelector('canvas'),mc=menu.querySelector('canvas');
      frames.push([read(ac,x,a.top+7),read(ac,x,a.bottom-7),read(mc,x,m.top+9),
        read(mc,x,m.bottom-9),read(mc,x,a.y+a.height/2)]);
    }
    return frames;
  });
  assert(frames.every(([buttonTop,buttonBottom,menuTop,menuBottom,outside])=>
    Math.min(buttonTop,buttonBottom,menuTop,menuBottom)>170 && outside<80),JSON.stringify(frames));
  await page.keyboard.press('Escape');
  await page.getByRole('listbox').waitFor({state:'hidden'});
}

try{
  for(const scenario of (process.env.WRITE_GLASS_SCENARIOS || 'late-after-startup,late-from-startup,webkit').split(',')){
    const safari=scenario==='webkit';
    const browser=await (safari?webkit:chromium).launch(safari?{executablePath:process.env.WRITE_WEBKIT}:
      {args:['--enable-unsafe-webgpu','--enable-unsafe-swiftshader','--use-angle=swiftshader','--enable-features=Vulkan','--use-vulkan=swiftshader']});
    try{
      const page=await browser.newPage({...devices['iPhone 13'],locale:'zh-CN',viewport:{width:393,height:708},serviceWorkers:'block'});
      await page.addInitScript(()=>localStorage.setItem("miles-write-render-settings-v1",JSON.stringify({powerSaving:false})));
      if(!safari)await page.addInitScript(delaySnapshots,scenario==='late-from-startup');
      await enter(page,url);
      await page.evaluate(async()=>{
        function put(db,store,value,key){
          return new Promise((resolve,reject)=>{
            const req=indexedDB.open(db);req.onerror=()=>reject(req.error);
            req.onsuccess=()=>{const d=req.result,tx=d.transaction(store,'readwrite');
              tx.objectStore(store).put(value,key);tx.oncomplete=()=>{d.close();resolve();};tx.onabort=()=>reject(tx.error);};
          });
        }
        await put(window.personalDatabase(),'boards',{uuid:'home',title:'HKDSE BAFS 损益表',manual:true},1);
        await put(window.personalDatabase(),'strokes',{id:'text',tool:'text',x:24,y:50,width:350,size:14,
          color:'#222222',text:'收入 Sales 480,000\n销售成本 252,000\n'.repeat(12)},[1,'text']);
      });
      await page.reload();
      await page.getByRole('combobox').locator(':scope[data-glass-ready]').waitFor();
      const backend=await page.locator('html').getAttribute('data-glass-renderer');
      await page.evaluate(()=>window.delayGlassSnapshot=true);
      await checkEdges(page);
      await checkEdges(page);
      const lensBackend=await page.getByRole('combobox').locator('canvas').getAttribute('data-renderer');
      assert.equal(lensBackend,backend,'the popup trigger presents on the selected backend');
      console.log(scenario,backend,'button and menu pixels matched all four edges on open and reopen');
    }finally{await browser.close();}
  }
}finally{await server.close();}
