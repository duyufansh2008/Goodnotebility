import assert from 'node:assert/strict';
import {chromium,webkit} from 'playwright';
import {enter,preview} from '../fixtures/accounts.mjs';

const server=await preview({preview:{host:'127.0.0.1',port:0}});
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/';

async function run(name){
  const requireGPU=name==='chromium' && process.env.WRITE_GLASS_BACKEND==='webgpu';
  const options=name==='webkit' && process.env.WRITE_WEBKIT?{executablePath:process.env.WRITE_WEBKIT}:
    requireGPU?{args:['--enable-unsafe-webgpu','--enable-unsafe-swiftshader','--use-angle=swiftshader','--enable-features=Vulkan','--use-vulkan=swiftshader']}:{};
  const browser=await ({chromium,webkit})[name].launch(options);
  try{
    const page=await browser.newPage({locale:'zh-CN',viewport:{width:820,height:700},hasTouch:true});
    const errors=[];
    page.on('pageerror',e=>errors.push(e.message));
    await enter(page,url);
    const pencil=page.getByRole('button',{name:'铅笔',exact:true});
    const toggle=page.getByRole('switch',{name:'手指书写',exact:true});
    const undo=page.getByRole('button',{name:'撤销',exact:true});
    const grid=()=>page.locator('main').evaluate(el=>['--gx','--gy','--grid'].map(property=>el.style.getPropertyValue(property)));
    const rows=()=>page.evaluate(()=>new Promise((resolve,reject)=>{
      const db=indexedDB.open(window.personalDatabase());
      db.onerror=()=>reject(db.error);
      db.onsuccess=()=>{
        const conn=db.result,read=conn.transaction('strokes').objectStore('strokes').getAll();
        read.onerror=()=>{conn.close();reject(read.error);};
        read.onsuccess=()=>{conn.close();resolve(read.result);};
      };
    }));
    const saved=()=>page.waitForFunction(()=>document.querySelector('.saved').textContent==='已存本机');
    const pointer=(type,id,x,y,device='touch')=>page.locator('.paper').evaluate((el,{type,id,x,y,device})=>{
      const down=type!=='up' && type!=='cancel';
      el.dispatchEvent(new PointerEvent('pointer'+type,{bubbles:true,pointerType:device,pointerId:id,
        clientX:x,clientY:y,width:16,height:16,button:0,buttons:down?1:0,pressure:down?.75:0}));
    },{type,id,x,y,device});
    const native=(type,target,changed=target)=>page.locator('.paper').evaluate((el,{type,target,changed})=>{
      const contacts=list=>list.map(([identifier,clientX,clientY])=>({identifier,clientX,clientY,radiusX:9,radiusY:9}));
      const event=new Event('touch'+type,{bubbles:true,cancelable:true});
      Object.defineProperties(event,{targetTouches:{value:contacts(target)},changedTouches:{value:contacts(changed)}});
      el.dispatchEvent(event);
    },{type,target,changed});

    await pencil.tap();
    assert.equal(await toggle.getAttribute('aria-checked'),'false');
    await toggle.locator('canvas').waitFor({state:'attached'});
    await page.waitForFunction(()=>{
      const c=document.querySelector('.finger-writing canvas');
      if(!c || c.width===300)return false;
      return c.getContext('2d').getImageData(c.width/2|0,c.height/4|0,1,1).data[3]>0;
    },null,{timeout:12000});
    if(requireGPU)assert.equal(await toggle.locator('canvas').getAttribute('data-renderer'),'webgpu');
    const initialView=await grid();
    await pointer('down',301,200,260);await pointer('move',301,270,260);await pointer('up',301,270,260);
    assert.notDeepEqual(await grid(),initialView);
    assert(await undo.isDisabled(),'a single-finger pan must not add undo history');

    await pencil.tap();await toggle.tap();
    assert.equal(await toggle.getAttribute('aria-checked'),'true');
    await page.reload();await page.locator('.paper.ready').waitFor();
    await pencil.tap();assert.equal(await toggle.getAttribute('aria-checked'),'true');
    const inkView=await grid();
    await pointer('down',302,180,220);await pointer('move',302,255,220);await pointer('up',302,260,220);
    await saved();
    assert.deepEqual(await grid(),inkView);
    assert.equal((await rows()).length,1);
    await undo.click();await saved();assert.deepEqual(await rows(),[]);
    await page.getByRole('button',{name:'重做',exact:true}).click();await saved();
    assert.equal((await rows()).length,1);

    // A second pointer switches to a gesture, even after the first contact drew a preview.
    await pointer('down',303,270,240);await pointer('move',303,300,240);
    await pointer('down',304,425,240);await pointer('move',304,540,240);
    await page.evaluate(()=>new Promise(requestAnimationFrame));
    assert.notEqual((await grid())[2],inkView[2]);
    await pointer('up',304,540,240);await pointer('move',303,315,240);await pointer('up',303,315,240);
    assert.equal((await rows()).length,1);

    // Safari also reports direct contacts as TouchEvents. Both paths describe a single stroke.
    await pointer('down',305,180,330);await native('start',[[11,180,330]]);
    await pointer('move',305,250,330);await native('move',[[11,250,330]]);
    await pointer('up',305,260,330);await native('end',[],[[11,260,330]]);
    await saved();assert.equal((await rows()).length,2);
    await native('start',[[12,120,470]]);await native('move',[[12,155,470]]);await native('end',[],[[12,185,470]]);
    await saved();assert.equal((await rows()).length,3);
    const beforePinch=(await grid())[2];
    await pointer('down',306,280,435);await native('start',[[13,280,435]]);
    await native('move',[[13,320,435]]);
    await pointer('down',307,465,435);await native('start',[[13,320,435],[14,465,435]],[[14,465,435]]);
    await native('move',[[13,320,435],[14,560,435]],[[14,560,435]]);
    await page.evaluate(()=>new Promise(requestAnimationFrame));
    assert.notEqual((await grid())[2],beforePinch);
    await native('end',[[13,320,435]],[[14,560,435]]);
    await native('end',[],[[13,320,435]]);
    assert.equal((await rows()).length,3);

    // A real pen takes priority over an unfinished finger stroke. A resting hand cannot move the paper.
    const beforePen=await grid();
    await pointer('down',308,240,380);await pointer('down',309,180,400,'pen');
    await pointer('move',308,350,380);await pointer('move',309,270,400,'pen');
    await pointer('up',309,275,400,'pen');await pointer('up',308,350,380);
    await saved();
    assert.equal((await rows()).length,4);
    assert.deepEqual(await grid(),beforePen);

    await pencil.tap();await toggle.focus();await page.keyboard.press('Space');
    assert.equal(await toggle.getAttribute('aria-checked'),'false');
    const restoredPan=await grid();
    await pointer('down',310,230,460);await pointer('move',310,310,460);await pointer('up',310,310,460);
    assert.notDeepEqual(await grid(),restoredPan);
    assert.equal((await rows()).length,4);
    assert.deepEqual(errors,[]);
    console.log(name,'glass toggle, persistence, pointer and native finger ink, pinch, undo/redo and Pencil priority passed');
  }finally{await browser.close();}
}

try{
  for(const name of (process.env.WRITE_ENGINES || 'chromium,webkit').split(','))await run(name);
}finally{await server.close();}
