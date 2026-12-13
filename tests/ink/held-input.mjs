import assert from 'node:assert/strict';
import { chromium, webkit } from 'playwright';
import { preview, enter } from '../fixtures/accounts.mjs';

const server=await preview({preview:{host:'127.0.0.1',port:0}});
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/';
async function exercise(engine,name){
  const browser=await engine.launch(name==='webkit' && process.env.WRITE_WEBKIT ? {executablePath:process.env.WRITE_WEBKIT}:{});
  try{
    const page=await browser.newPage({locale:'zh-CN',viewport:{width:1024,height:768},hasTouch:true});
    const errors=[];page.on('pageerror',e=>errors.push(e.message));
    await enter(page,url);await page.locator('canvas.paper.ready').waitFor();
    await page.evaluate(()=>{
      const paper=document.querySelector('.paper');
      paper.setPointerCapture=()=>{};
      window.sendPen=(type,x,y)=>{
        paper.dispatchEvent(new PointerEvent(type,{bubbles:true,pointerId:501,pointerType:'pen',button:0,buttons:type==='pointerup'?0:1,
          pressure:type==='pointerup'?0:.45,tiltX:25,clientX:x,clientY:y}));
      };
      window.fingers=(type,contacts)=>{
        const e=new Event(type,{bubbles:true,cancelable:true});
        const touches=contacts.map(([identifier,x,y])=>({identifier,clientX:x,clientY:y,radiusX:24,radiusY:22,touchType:'direct'}));
        Object.defineProperties(e,{targetTouches:{value:touches},changedTouches:{value:touches}});
        paper.dispatchEvent(e);
      };
    });
    const raw=await page.evaluate(()=>{
      const canvas=document.querySelector('.paper'),shadow=document.querySelector('.barrel-shadow'),cursor=document.querySelector('.nib-cursor');
      const packet=(x,t,tiltX,tiltY)=>{
        const e=new PointerEvent('pointerrawupdate',{pointerType:'pen',pointerId:501,clientX:x,clientY:90,tiltX,tiltY});
        Object.defineProperty(e,'timeStamp',{value:t});canvas.dispatchEvent(e);
      };
      const now=performance.now()-25;
      packet(90,now,30,0);
      const angle=shadow.style.transform;
      packet(98,now+8,0,42);
      const turned=shadow.style.transform;
      packet(106,now+16,0,42);
      return {angle,turned,x:new DOMMatrix(cursor.style.transform).m41};
    });
    assert.notEqual(raw.turned,raw.angle,'barrel rotates inside the raw input callback');
    assert.ok(raw.x>106 && raw.x<=110,'short, bounded position lead');
    await page.waitForFunction(()=>new DOMMatrix(document.querySelector('.nib-cursor').style.transform).m41===106);
    await page.evaluate(()=>{
      fingers('touchstart',[[8,200,250],[9,400,250]]);
      fingers('touchmove',[[8,150,250],[9,450,250]]);
    });
    const grid=()=>page.locator('main').evaluate(el=>el.style.getPropertyValue('--grid'));
    assert.equal(await grid(),'36px');
    await page.evaluate(()=>{fingers('touchmove',[[8,200,250],[9,400,250]]);fingers('touchend',[]);});
    await page.evaluate(()=>{
      sendPen('pointerdown',300,200);
      for(let i=1;i<=20;i++)sendPen('pointermove',300+i*6,200+3*Math.sin(Math.PI*i/20));
      fingers('touchstart',[[8,200,250],[9,400,250]]);fingers('touchmove',[[8,100,250],[9,500,250]]);fingers('touchend',[]);
    });
    assert.equal(await grid(),'24px');
    await page.waitForTimeout(550);await page.evaluate(()=>window.paperSettled());
    assert.ok(await page.locator('.paper').evaluate(c=>{
      const r=c.width/c.clientWidth;return window.paperPixels(c).getImageData(360*r,200*r,1,1).data[3]>0;
    }),'shape already straight before lift');
    await page.evaluate(()=>{sendPen('pointermove',430,190);sendPen('pointerup',430,190);});
    await page.waitForFunction(()=>document.querySelector('.saved').textContent==='已存本机');
    const read=()=>page.evaluate(async()=>{
      const db=await new Promise(resolve=>{const q=indexedDB.open(window.personalDatabase());q.onsuccess=()=>resolve(q.result);});
      try{return await new Promise(resolve=>{const q=db.transaction('strokes').objectStore('strokes').getAll();q.onsuccess=()=>resolve(q.result);});}
      finally{db.close();}
    });
    const rows=await read();assert.equal(rows.length,1);assert.equal(rows[0].shape.kind,'line');
    const start=rows[0].points[0];
    assert.ok(rows[0].points.some(p=>p.y>start.y+2));assert.ok(Math.abs(rows[0].shape.x-start.x-65)<.01);
    await page.getByRole('button',{name:'撤销'}).click();await page.waitForFunction(()=>document.querySelector('.saved').textContent==='已存本机');
    assert.equal((await read()).length,0);
    await page.getByRole('button',{name:'重做'}).click();await page.waitForFunction(()=>document.querySelector('.saved').textContent==='已存本机');
    assert.equal((await read()).length,1);await page.reload();await page.locator('.paper.ready').waitFor();
    assert.deepEqual((await read())[0].shape,rows[0].shape);
    await page.getByRole('button',{name:'荧光笔',exact:true}).click();assert.equal(await page.getByRole('slider',{name:'荧光笔角度'}).count(),1);
    const gpu=await page.evaluate(()=>!!document.createElement('canvas').getContext('webgl2'));
    if(gpu)await page.waitForSelector('.tools[data-glass-ready] > :is(.glass-surface,.live-lenses):not([hidden])');
    await page.keyboard.press('Escape');
    if(process.env.WRITE_SCREENSHOT)await page.screenshot({path:process.env.WRITE_SCREENSHOT+'-'+name+'.png'});
    assert.deepEqual(errors,[]);console.log(name,'held shapes, pinch, pressure, undo and glass controls OK, WebGL2:',gpu);
  }finally{await browser.close();}
}
try{
 await exercise(chromium,'chromium');await exercise(webkit,'webkit');
}finally{await server.close();}
