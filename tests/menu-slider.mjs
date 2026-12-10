import assert from 'node:assert/strict';
import { chromium, webkit } from 'playwright';
import { preview } from 'vite';

const server=process.env.WRITE_URL?null:await preview({preview:{host:'127.0.0.1',port:0}});
const url=process.env.WRITE_URL || 'http://127.0.0.1:'+server.httpServer.address().port+'/write/';
try{
  for(const name of (process.env.WRITE_ENGINES || 'chromium,webkit').split(',')){
    const engine={webkit,chromium}[name];
    const browser=await engine.launch(name==='webkit' && process.env.WRITE_WEBKIT?{executablePath:process.env.WRITE_WEBKIT}:{});
    try{
      const page=await browser.newPage({viewport:{width:1280,height:840},hasTouch:true});
      page.setDefaultTimeout(10000);
      const errors=[];page.on('pageerror',e=>errors.push(e.message));
      const button=label=>page.getByRole('button',{name:label,exact:true});
      await page.goto(url);await page.locator('.paper.ready').waitFor();
      await button('铅笔').click();
      const slider=page.getByRole('slider',{name:'铅笔粗细'});
      // Read independent positions while the same physical mouse button stays down.
      await page.waitForFunction(()=>document.querySelector('.glass-slider')?.clientWidth>0);
      await page.locator('#tool-options').evaluate(el=>Promise.all(el.getAnimations().map(a=>a.finished)));
      const {x,y,width,height}=await slider.boundingBox(),cy=y+height/2;
      await page.mouse.move(x+26,cy);await page.mouse.down();
      const sizes=[];
      for(const f of [.35,.55,.8]){await page.mouse.move(x+width*f,cy,{steps:4});sizes.push(Number(await slider.inputValue()));}
      assert(sizes[0]<sizes[1] && sizes[1]<sizes[2],'continuous drag '+sizes);
      await page.mouse.move(x+width+30,cy);await page.mouse.up();
      assert.equal(await slider.inputValue(),'18');
      await page.mouse.click(x+width*.15,cy);
      const thin=Number(await slider.inputValue());assert(thin<6 && thin>1);
      await page.mouse.move(130,300);await page.mouse.down();await page.mouse.move(280,300,{steps:5});await page.mouse.up();
      await page.waitForFunction(()=>document.querySelector('.saved')?.textContent==='已存本机');
      const stored=await page.evaluate(async()=>{
        const db=await new Promise(resolve=>{const q=indexedDB.open('miles-write-notebook');q.onsuccess=()=>resolve(q.result);});
        try{return await new Promise(resolve=>{const q=db.transaction('strokes').objectStore('strokes').getAll();q.onsuccess=()=>resolve(q.result.at(-1).size);});}finally{db.close();}
      });
      assert.equal(stored,thin);
      for(const [id,label] of [['options','画布选项'],['file-panel','文档']]){
        const frames=await page.evaluate(async({id,label})=>{
          const trigger=document.querySelector('button[aria-label="'+label+'"]');
          const trace=[],start=performance.now(),a=trigger.getBoundingClientRect();trigger.click();
          return new Promise((resolve,reject)=>{
            function record(){
              const panel=document.getElementById(id),skin=panel?.querySelector('.menu-skin'),list=panel?.querySelector('.menu-list');
              if(panel && skin){
                const g=skin.getBoundingClientRect(),b=panel.getBoundingClientRect(),opacity=+getComputedStyle(list).opacity;
                trace.push({width:g.width,height:g.height,left:g.left,top:g.top,opacity,clip:list.style.clipPath,goalW:b.width,goalH:b.height});
                if(panel.dataset.landed==='true')return resolve({trace,buttonWidth:a.width,buttonX:a.x,buttonY:a.y});
              }
              if(performance.now()-start>6000)return reject(Error(id+' did not land: '+JSON.stringify({expanded:trigger.ariaExpanded,frame:trace.at(-1),active:document.activeElement?.outerHTML?.slice(0,110)})));
              requestAnimationFrame(record);
            }
            requestAnimationFrame(record);
          });
        },{id,label});
        const {trace,buttonWidth,buttonX,buttonY}=frames,first=trace.find(f=>f.width>0),last=trace.at(-1);
        assert(first && Math.abs(first.width-buttonWidth)<5 && Math.abs(first.left-buttonX)<7 && Math.abs(first.top-buttonY)<7,'menu begins at its button');
        assert(trace.some(f=>f.width>buttonWidth+5 && f.width<last.width-3 && f.opacity<.97 && f.clip),'content reveal follows the moving outline');
        assert(Math.abs(last.width-last.goalW)<1 && Math.abs(last.height-last.goalH)<1 && last.opacity===1,'glass covers all rows');
        const panel=page.locator('#'+id),c=panel.locator('canvas.glass-surface');
        if(await c.isVisible()){
          const surface=await c.boundingBox();
          assert(surface.width>=last.width && surface.height>=last.height,'GPU canvas covers the whole menu');
        }
        if(process.env.WRITE_SCREENSHOT)await page.screenshot({path:process.env.WRITE_SCREENSHOT+'-'+name+'-'+id+'.png'});
        const trigger=button(label);
        await trigger.click();await page.waitForFunction(id=>{const m=document.getElementById(id);return m?.inert && m.querySelector('.menu-skin').offsetWidth>0;},id);
        await trigger.evaluate(el=>el.click());
        await page.waitForFunction(id=>document.getElementById(id)?.dataset.landed==='true',id);
        await page.keyboard.press('Escape');await panel.waitFor({state:'detached'});
      }
      assert.deepEqual(errors,[]);
      console.log(name,'mouse drag, saved stroke width, first frame, full menu glass and interrupted transitions passed');
    }finally{await browser.close();}
  }
}finally{await server?.close();}
