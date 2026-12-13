import assert from 'node:assert/strict';
import {chromium,webkit} from 'playwright';
import {enter,preview,installPaperReader} from '../fixtures/accounts.mjs';

const server=process.env.WRITE_URL?null:await preview({preview:{host:'127.0.0.1',port:0}});
const url=process.env.WRITE_URL || 'http://127.0.0.1:'+server.httpServer.address().port+'/write/';
try{
  for(const name of (process.env.WRITE_ENGINES || 'chromium,webkit').split(',')){
    const browser=await ({chromium,webkit})[name].launch(name==='webkit'?{executablePath:process.env.WRITE_WEBKIT}:{});
    try{
      const page=await browser.newPage({viewport:{width:390,height:760},deviceScaleFactor:3,hasTouch:true,isMobile:true,serviceWorkers:'block'});
      if(server)await enter(page,url);
      else{
        await installPaperReader(page);
        await page.route('**/write/api/**',route=>route.fulfill({json:{role:'user'}}));
        await page.goto(url+'open.html');await page.locator('.library [data-board]').first().click();await page.locator('.paper.ready').waitFor();
      }
      if(name==='chromium'){
        const client=await page.context().newCDPSession(page);
        const send=(type,...xs)=>client.send('Input.dispatchTouchEvent',{type,touchPoints:xs.map((x,id)=>({id,x,y:300,radiusX:8,radiusY:8}))});
        const view=()=>page.evaluate(async()=>{
          await new Promise(resolve=>requestAnimationFrame(()=>queueMicrotask(resolve)));
          const style=document.querySelector('main').style;
          return [parseFloat(style.getPropertyValue('--gx')),parseFloat(style.getPropertyValue('--grid'))/24];
        });
        await send('touchStart',100);await send('touchMove',101);
        const first=await view();
        await send('touchStart',101,201);await send('touchMove',101,203);
        const pinch=await view();
        await send('touchMove',101,201);await send('touchMove',100,200);await send('touchEnd');await view();
        console.log('Chromium browser input',JSON.stringify({first,pinch}));
        assert.equal(first[0],1);
        assert(Math.abs(pinch[1]-1.02)<0.001);
      }
      const results=await page.evaluate(async()=>{
        const paper=document.querySelector('.paper'),grid=document.querySelector('main').style;
        paper.setPointerCapture=()=>{};
        const next=()=>new Promise(resolve=>requestAnimationFrame(()=>queueMicrotask(resolve)));
        const p=(kind,id,x)=>paper.dispatchEvent(new PointerEvent('pointer'+kind,{bubbles:true,
          pointerType:'touch',pointerId:id,clientX:x,clientY:300,button:0,buttons:kind==='up'?0:1}));
        const n=(kind,hands,changed=hands)=>{
          const contacts=list=>list.map(([identifier,clientX])=>({identifier,clientX,clientY:300,radiusX:8,radiusY:8}));
          const e=new Event('touch'+kind,{bubbles:true,cancelable:true});
          Object.defineProperties(e,{targetTouches:{value:contacts(hands)},changedTouches:{value:contacts(changed)}});
          paper.dispatchEvent(e);
        };
        const values=()=>[parseFloat(grid.getPropertyValue('--gx')),parseFloat(grid.getPropertyValue('--gy')),
          parseFloat(grid.getPropertyValue('--grid'))/24];
        const records=[];
        p('down',41,100);n('start',[[11,100]]);
        p('move',41,101);await next();records.push(['first pointer pixel before touchmove',values(),[1,0,1]]);
        n('move',[[11,101]]);await next();records.push(['duplicate native sample',values(),[1,0,1]]);
        p('down',42,201);n('start',[[11,101],[22,201]],[[22,201]]);
        p('move',42,203);await next();records.push(['small pinch before touchmove',values(),[-1,-6,1.02]]);
        n('move',[[11,101],[22,203]],[[22,203]]);
        p('up',42,205);n('end',[[11,101]],[[22,205]]);
        await next();records.push(['final pinch sample on lift',values(),[-3,-12,1.04]]);
        p('move',41,102);n('move',[[11,102]]);
        p('up',41,103);n('end',[],[[11,103]]);
        await next();records.push(['one finger continues through last pixel',values(),[-1,-12,1.04]]);
        // Native-only contacts can move between the last move event and a membership change.
        n('start',[[31,160]]);n('start',[[31,164],[32,264]],[[32,264]]);
        await next();records.push(['pan already travelled when second finger lands',values(),[3,-12,1.04]]);
        n('move',[[31,154],[32,274]]);
        n('end',[[31,152]],[[32,276]]);
        await next();records.push(['native two-finger endpoint and fixed midpoint',values(),[-47.64,-86.88,1.2896]]);
        n('end',[],[[31,152]]);await next();
        return records;
      });
      for(const [label,got,want] of results)assert(got.every((v,i)=>Math.abs(v-want[i])<0.001),label+': '+got+' expected '+want);
      console.log(name,results.length,'touch navigation checks passed');
    }finally{await browser.close();}
  }
}finally{await server?.close();}
