import assert from 'node:assert/strict';
import {chromium,webkit} from 'playwright';
import {enter,preview} from '../fixtures/accounts.mjs';

const server=await preview({preview:{host:'127.0.0.1',port:0}});
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/';
const subject='fixture-person';

try{
  for(const engine of (process.env.WRITE_ENGINES || 'chromium,webkit').split(',')){
    const browser=await ({chromium,webkit})[engine].launch(engine==='webkit'?{executablePath:process.env.WRITE_WEBKIT}:{});
    try{
      const page=await browser.newPage({locale:'en',viewport:{width:760,height:640},hasTouch:true,reducedMotion:'reduce'});
      const errors=[];page.on('pageerror',error=>errors.push(error.message));
      await enter(page,url);
      await page.locator('canvas.paper.ready').waitFor();
      const point=(x,y,t)=>({x,y,t,p:.55,alt:Math.PI/2,az:0,roll:0});
      const rows=[
        {id:'a-ink',tool:'pencil',size:3,angle:0,points:[point(100,111,1),point(188,112,2)]},
        {id:'b-ink',tool:'marker',size:12,angle:0,points:[point(101,150,1),point(189,151,2)]},
        {id:'c-elsewhere',tool:'pencil',size:3,angle:0,points:[point(343,230,1),point(368,231,2)]},
      ];
      await page.getByLabel('Import a file',{exact:true}).setInputFiles({
        name:'ink.mileswrite',mimeType:'application/json',
        buffer:Buffer.from(JSON.stringify({format:'miles-write',version:1,strokes:rows})),
      });
      const draw=async points=>{
        await page.mouse.move(...points[0]);await page.mouse.down();
        for(const p of points.slice(1))await page.mouse.move(...p,{steps:6});
        await page.mouse.up();
      };
      const cdp=engine==='chromium'?await page.context().newCDPSession(page):undefined;
      const trace=async points=>{
        if(!cdp){await draw(points);return;}
        const send=(type,p)=>cdp.send('Input.dispatchTouchEvent',{type,touchPoints:p?[{x:p[0],y:p[1],id:1}]:[]});
        await send('touchStart',points[0]);
        for(const p of points.slice(1))await send('touchMove',p);
        await send('touchEnd');
      };
      const stored=()=>page.evaluate(async subject=>{
        const db=await new Promise((resolve,reject)=>{
          const req=indexedDB.open('miles-write-personal:'+subject);req.onsuccess=()=>resolve(req.result);req.onerror=reject;
        });
        const tx=db.transaction('strokes'), req=tx.objectStore('strokes').getAll();
        const rows=await new Promise((resolve,reject)=>{req.onsuccess=()=>resolve(req.result);req.onerror=reject;});
        db.close();return rows;
      },subject);
      await page.waitForFunction(()=>document.querySelector('.saved')?.textContent==='Saved on this device');
      for(let attempt=0;attempt<30 && (await stored()).length!==3;attempt++)await page.waitForTimeout(30);
      assert.equal((await stored()).length,3);
      const lasso=page.getByRole('button',{name:'Lasso',exact:true});
      await lasso.click();
      const screen=points=>page.locator('.document-layer').evaluate((el,points)=>{
        const transform=new DOMMatrix(el.style.transform);
        return points.map(([x,y])=>{const p=new DOMPoint(x,y).matrixTransform(transform);return [p.x,p.y];});
      },points);
      const around=[[72,86],[215,86],[215,177],[72,177],[72,86]];
      await trace(await screen(around));
      await page.getByText('2 selected',{exact:true}).waitFor();
      await page.getByRole('button',{name:'Group',exact:true}).click();
      await page.getByRole('button',{name:'Ungroup',exact:true}).waitFor();
      const move=page.getByRole('button',{name:'Move selected ink',exact:true});
      let pos=await move.boundingBox();
      await trace([[pos.x+35,pos.y+23],[pos.x+75,pos.y+95],[pos.x+100,pos.y+105]]);
      await page.waitForFunction(()=>document.querySelector('.saved')?.textContent==='Saved on this device');
      const moved=await stored();
      assert.equal(moved[0].group,moved[1].group);
      assert(moved[0].points[0].x>rows[0].points[0].x+60);
      assert(moved[0].points[0].y>rows[0].points[0].y+75);
      assert.deepEqual(moved[2],rows[2]);
      const resize=page.getByRole('button',{name:'Resize selected ink',exact:true});
      pos=await resize.boundingBox();
      await trace([[pos.x+20,pos.y+20],[pos.x+55,pos.y+39],[pos.x+66,pos.y+46]]);
      await page.waitForFunction(()=>document.querySelector('.saved')?.textContent==='Saved on this device');
      const scaled=await stored();
      assert(scaled[0].size>moved[0].size);
      await page.getByRole('button',{name:'Undo',exact:true}).click();
      await page.waitForFunction(()=>document.querySelector('.saved')?.textContent==='Saved on this device');
      assert.deepEqual(await stored(),moved);
      await page.getByRole('button',{name:'Redo',exact:true}).click();
      await page.waitForFunction(()=>document.querySelector('.saved')?.textContent==='Saved on this device');
      assert.deepEqual(await stored(),scaled);
      await page.reload();await page.locator('canvas.paper.ready').waitFor();await lasso.click();
      const at=scaled[0].points[0];
      await draw(await screen([[at.x-5,at.y-6],[at.x+22,at.y-6],[at.x+22,at.y+6],[at.x-5,at.y+6],[at.x-5,at.y-6]]));
      await page.getByText('2 selected',{exact:true}).waitFor();
      await page.getByRole('button',{name:'Ungroup',exact:true}).click();
      await page.waitForFunction(()=>document.querySelector('.saved')?.textContent==='Saved on this device');
      assert.equal((await stored())[0].group,undefined);
      assert.deepEqual(errors,[]);
      console.log(engine,'lasso, group, move, scale, undo/redo, reload and ungroup passed');
    }finally{await browser.close();}
  }
}finally{await server.close();}
