import assert from 'node:assert/strict';
import {chromium,webkit} from 'playwright';
import {enter,preview} from '../fixtures/accounts.mjs';

const server=await preview({preview:{host:'127.0.0.1',port:0}});
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/';

try{
  for(const engine of (process.env.WRITE_ENGINES || 'chromium,webkit').split(',')){
    const browser=await ({chromium,webkit})[engine].launch(engine==='webkit'?{executablePath:process.env.WRITE_WEBKIT}:{});
    try{
      const page=await browser.newPage({locale:'zh-CN',viewport:{width:390,height:760},hasTouch:true,isMobile:true,reducedMotion:'reduce',serviceWorkers:'block'});
      await enter(page,url);
      await page.getByRole('button',{name:'搜索 · 询问画布助教'}).tap();
      const card=page.locator('.assistant-frame[data-stage=ready]');
      const header=card.locator('header');
      const close=card.getByRole('button',{name:'关闭画布助教'});
      const history=card.getByRole('button',{name:'历史对话',exact:true});
      await header.waitFor();
      await history.waitFor();
      const client=engine==='chromium'?await page.context().newCDPSession(page):undefined;
      async function drag(x,y,dx,dy){
        if(client){
          await client.send('Input.dispatchTouchEvent',{type:'touchStart',touchPoints:[{x,y}]});
          for(const step of [.5,1])
            await client.send('Input.dispatchTouchEvent',{type:'touchMove',touchPoints:[{x:x+dx*step,y:y+dy*step}]});
          await client.send('Input.dispatchTouchEvent',{type:'touchEnd',touchPoints:[]});
        }else{
          await page.mouse.move(x,y);await page.mouse.down();await page.mouse.move(x+dx,y+dy,{steps:4});await page.mouse.up();
        }
      }
      const camera=()=>page.locator('.document-layer').evaluate(el=>el.style.transform);
      const fixed=await camera();
      const before=await card.boundingBox(),edge=await header.boundingBox();
      await drag(Math.round(edge.x+edge.width*.62),Math.round(edge.y+6),-36,23);
      const moved=await card.boundingBox();
      assert(Math.abs(moved.x-before.x+36)<2);
      assert(Math.abs(moved.y-before.y-23)<2);
      assert.equal(await camera(),fixed);

      const button=await close.boundingBox();
      await drag(Math.round(button.x+button.width/2),Math.round(button.y+button.height/2),-20,28);
      const after=await card.boundingBox();
      assert(Math.abs(after.x-moved.x+20)<2);
      assert(Math.abs(after.y-moved.y-28)<2);
      assert.equal(await camera(),fixed);
      await history.tap();
      await card.getByRole('button',{name:'返回当前对话',exact:true}).waitFor();
      await close.tap();
      await card.waitFor({state:'detached'});
      console.log(engine,'header drag from the right and from the close button; History and Close taps passed');
    }finally{await browser.close();}
  }
}finally{await server.close();}
