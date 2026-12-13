import assert from 'node:assert/strict';
import {chromium,webkit} from 'playwright';
import {enter,fixtureAdminEmail,fixtureSession,preview} from '../fixtures/accounts.mjs';
import {bins,reportPath} from '../../src/render/report-shape.mjs';

const service=await preview({preview:{host:'127.0.0.1',port:0}},fixtureAdminEmail);
const origin='http://127.0.0.1:'+service.httpServer.address().port;
const url=origin+'/write/';
const settings='miles-write-render-settings-v1';
const report='miles-write-render-report-v1';
try {
  for (const name of (process.env.WRITE_ENGINES||'chromium,webkit').split(',')) {
    const safari=name==='webkit';
    const browser=await (safari?webkit:chromium).launch(safari?{executablePath:process.env.WRITE_WEBKIT}:{
      args:['--enable-unsafe-webgpu','--enable-unsafe-swiftshader','--use-angle=swiftshader','--enable-features=Vulkan','--use-vulkan=swiftshader']});
    try {
      const ctx=await browser.newContext({viewport:{width:820,height:980},hasTouch:true,locale:'zh-CN'});
      await ctx.addInitScript(()=>{
        Object.defineProperty(Navigator.prototype,'maxTouchPoints',{get:()=>5});
        Object.defineProperty(Navigator.prototype,'userAgent',{get:()=> 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Version/26.0 Safari/605.1.15'});
      });
      const page=await ctx.newPage(),errors=[];
      page.on('pageerror',error=>errors.push(String(error)));
      page.on('response',async response=>{if(response.url()===origin+reportPath && response.status()!==204)console.error(response.status(),await response.text().catch(()=>''));});
      await enter(page,url);
      await page.waitForFunction(()=>document.documentElement.dataset.renderVariant==='current');
      await page.waitForFunction(()=>navigator.serviceWorker.controller);
      await page.goto(url+'settings.html#performance');
      const selector=page.getByRole('combobox',{name:'选择渲染模式'});
      await selector.waitFor();
      assert(await page.getByText('还没有性能样本',{exact:true}).isVisible());
      // React can show the new button before the renderer's reload commits.
      // Wait for the replacement document before opening the board.
      const apply=async name=>Promise.all([
        page.waitForEvent('load'),page.getByRole('button',{name,exact:true}).click()
      ]);
      async function choose(label,variant) {
        await selector.click();
        await page.getByRole('option',{name:label,exact:true}).click();
        await apply('应用并重新加载');
        await page.waitForFunction(variant=>document.documentElement.dataset.renderVariant===variant,variant);
        await selector.waitFor();
      }
      await choose('原版渲染','previous');
      await apply('开始采样');
      await page.getByRole('button',{name:'结束采样'}).waitFor();
      const CDP=safari?null:await ctx.newCDPSession(page);
      async function marks(waitGPU=false) {
        await page.goto(url+'open.html');await page.locator('.library [data-board]').first().click();
        if(waitGPU) await page.waitForFunction(()=>document.querySelector('canvas.paper')?.dataset.renderer?.startsWith('webgpu'));
        else await page.locator('canvas.paper.ready').waitFor();
        if(CDP){
          for(let i=0;i<5;i++){
            const x=180+i*38,y=220+i*25;
            const send=(type,x,y,buttons)=>CDP.send('Input.dispatchMouseEvent',{
              type,x,y,button:type==='mouseMoved'?'none':'left',buttons,clickCount:1,pointerType:'pen',force:buttons?.55:0});
            await send('mousePressed',x,y,1);
            for(let k=1;k<5;k++)await send('mouseMoved',x+k*5,y+k*2,1);
            await send('mouseReleased',x+20,y+8,0);
            await page.waitForTimeout(45);
          }
        }else {
          await page.mouse.move(185,233);
          await page.mouse.down();
          for(let step=1;step<=10;step++){
            await page.mouse.move(185+step*6,233+step*2);
            await page.waitForTimeout(20);
          }
          await page.mouse.up();
        }
        await page.waitForFunction(()=>document.querySelector('.paper')?.dataset.renderer!=='initializing');
        await page.mouse.move(335,370);
        for(let step=0;step<24;step++){
          await page.mouse.wheel(0,step%2?24:-24);
          await page.waitForTimeout(35);
        }
        await page.waitForTimeout(250);
      }
      await marks(!safari);
      const posted=page.waitForResponse(r=>r.url()===origin+reportPath && r.request().method()==='POST' && r.status()===204);
      await page.goto(url+'settings.html#performance');
      await posted;
      await page.waitForFunction(key=>JSON.parse(localStorage.getItem(key)).uploaded>0,report);
      await choose('最新版 WebGPU','current');
      await marks(!safari);
      await page.goto(url+'settings.html#performance');
      await page.getByText('本机模式对照',{exact:true}).waitFor();
      const result=await page.evaluate(key=>JSON.parse(localStorage.getItem(key)),report);
      assert.deepEqual([...new Set(Object.values(result.local).map(g=>g.variant))].sort(),['current','previous']);
      for(const [key,g] of Object.entries(result.local)){
        assert.equal(g.device,'ipad');
        assert.equal(key,[g.mode,g.variant,g.device,g.paper,g.glass,g.atlas,g.controls,g.build,g.powerSaving].join('/'));
      }
      // A fallback can split pen and navigation samples between backends.
      for(const variant of ['current','previous']){
        const groups=Object.values(result.local).filter(g=>g.variant===variant);
        const sampled=metric=>groups.some(g=>g.metrics[metric]?.some(n=>n>0));
        for(const metric of ['frameMs','frameFps','navigationFps','writingFps'])assert(sampled(metric),variant+' '+metric);
        assert.equal(sampled('inkMs'),!!CDP,'only trusted pen events are sampled');
      }
      const toggle=page.getByRole('switch',{name:'把性能统计发送给 Goodnotebility'});
      await toggle.click();
      await page.getByText('采样只保存在此浏览器',{exact:true}).waitFor();
      await ctx.setOffline(true);
      await choose('自动选择','current');
      await marks();
      await page.goto(url+'settings.html#performance');
      await page.getByText('本机模式对照',{exact:true}).waitFor();
      assert.equal(await page.evaluate(key=>JSON.parse(localStorage.getItem(key)).queue.length,report),0);
      assert.equal(await page.evaluate(key=>JSON.parse(localStorage.getItem(key)).share,settings),false);
      await ctx.setOffline(false);
      assert.equal((await ctx.request.get(origin+reportPath)).status(),403);
      const admin=await browser.newContext();
      await fixtureSession(await admin.newPage(),url,'fixture-owner');
      const aggregate=await admin.request.get(origin+reportPath+'?device=ipad');
      assert.equal(aggregate.status(),200);
      const data=await aggregate.json();
      assert.equal(data.device,'ipad');
      assert(data.groups.some(group=>group.variant==='previous' && group.metrics.frameMs.count>0 && group.metrics.frameFps?.count>0));
      const hist=Array(bins.inkMs.length+1).fill(0);
      hist[0]=4;
      const batch={id:crypto.randomUUID(),build:'index-integrity-'+name,device:'other',mode:'previous',variant:'previous',
        paper:'canvas2d',glass:'webgl2',atlas:'webgl2',controls:'css',metrics:{inkMs:hist}};
      const post=(payload,requestOrigin=origin)=>ctx.request.post(origin+reportPath,{data:payload,headers:{Origin:requestOrigin}});
      assert.equal((await post(batch,'https://invalid.test')).status(),403);
      assert.equal((await post({...batch,metrics:{inkMs:[-1]}})).status(),422);
      assert.equal((await post({...batch,metrics:{inkMs:hist},extra:'x'.repeat(4500)})).status(),413);
      assert.equal((await post(batch)).status(),204);
      assert.equal((await post(batch)).status(),204);
      const dedup=await (await admin.request.get(origin+reportPath+'?device=other')).json();
      assert.equal(dedup.groups.find(g=>g.build===batch.build).batches,1);
      const fps=Array(bins.frameFps.length+1).fill(0);
      fps[111]=3;
      for(const powerSaving of [false,true]){
        assert.equal((await post({...batch,id:crypto.randomUUID(),powerSaving,
          ...(powerSaving?{glass:'off',controls:'off',atlas:'off'}:{}),metrics:{frameFps:fps,writingFps:fps}})).status(),204);
      }
      assert.equal((await post({...batch,id:crypto.randomUUID(),powerSaving:"false"})).status(),422);
      const saved=await (await admin.request.get(origin+reportPath+'?device=other')).json();
      const rates=saved.groups.filter(g=>g.build===batch.build && g.powerSaving!==undefined);
      assert.equal(rates.length,2);
      assert(rates.some(g=>g.powerSaving && g.glass==='off' && g.atlas==='off' && g.controls==='off'));
      assert(rates.every(g=>g.metrics.frameFps.p50.value===111 && g.metrics.writingFps.p50.value===111));
      const oldBuild='index-ByY6bSrq';
      const histogram=key=>[1,...bins[key].map(()=>0)];
      assert.equal((await post({...batch,id:crypto.randomUUID(),build:oldBuild,variant:'current',mode:'webgpu',
        metrics:{inkMs:hist,uploadKiB:histogram('uploadKiB'),cachePercent:histogram('cachePercent')}})).status(),204);
      const historical=await (await admin.request.get(origin+reportPath+'?device=other')).json();
      assert.deepEqual(Object.keys(historical.groups.find(g=>g.build===oldBuild).metrics),['inkMs']);
      assert.deepEqual(errors,[]);
      await admin.close();
      await ctx.close();
      console.log(name,'renderer selection, local distributions, upload, administrator aggregation, retention dimensions and offline switch passed');
    } finally {await browser.close();}
  }
} finally {await service.close();}
