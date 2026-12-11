import assert from 'node:assert/strict';
import {chromium,webkit} from 'playwright';
import {accounts,preview,installPaperReader,fixtureSession} from './accounts.mjs';
const server=await preview({preview:{host:'127.0.0.1',port:0}});
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/';
try{
  for(const name of (process.env.WRITE_ENGINES || 'chromium,webkit').split(',')){
    const b=await ({chromium,webkit})[name].launch(name==='webkit' && process.env.WRITE_WEBKIT?{executablePath:process.env.WRITE_WEBKIT}:{});
    try{
      const a=await b.newPage({locale:'zh-CN',viewport:{width:900,height:720}}),u=await b.newPage({locale:'zh-CN',viewport:{width:390,height:720}});
      const errors=[];for(const p of [a,u])p.on('pageerror',e=>errors.push(e.message));
      const req=(p,path,method='GET',data)=>p.request.fetch(url+'api/'+path,{method,headers:{Origin:new URL(url).origin},data});
      assert.equal((await req(u,'journal')).status(),401);
      for(const [p,role] of [[a,'admin'],[u,'user']]){
        await installPaperReader(p);
        if(role==='user'){
          await p.goto(url);
          await p.getByRole('button',{name:'使用 Google 账户登录'}).waitFor();
          assert.equal(await p.locator('input').count(),0);
          await fixtureSession(p,url);await p.goto(url+'open.html');
        }else{
          await p.goto(url+'admin.html');
          await p.getByLabel('帐号',{exact:true}).fill(accounts.admin.username);
          await p.getByLabel('密码',{exact:true}).fill(accounts.admin.password);
          await p.getByRole('button',{name:'登录',exact:true}).click();
        }
        await p.locator('.paper.ready').waitFor();
        assert.equal((await (await req(p,'session')).json()).role,role);
        assert.equal(await p.getByRole('button',{name:'画布选项'}).count(),0);
        await p.getByRole('button',{name:'更新日志',exact:true}).click();
        await p.getByRole('main',{name:'更新日志',exact:true}).waitFor();
        await p.locator('.paper.ready').waitFor();
      }
      assert.equal((await req(u,'journal','PATCH',{changes:[]})).status(),403);
      assert.equal(await u.getByRole('button',{name:'铅笔',exact:true}).count(),0);
      assert.match(await u.getByRole('combobox').innerText(),/更新日志/);
      // Compare actual reader pixels at the same world point after a live stroke and undo.
      await u.setViewportSize({width:900,height:720});
      await u.reload();await u.locator('.paper.ready').waitFor();
      await u.waitForFunction(()=>!document.querySelector('.type-reveal'));
      const readerInk=()=>u.evaluate(()=>{
        const c=document.querySelector('.paper'),k=c.width/c.clientWidth;
        const z=parseFloat(document.querySelector('main').style.getPropertyValue('--grid'))/24;
        return window.paperPixels(c).getImageData(Math.round(690*k*z),Math.round(414*k*z),1,1).data[3];
      });
      await a.bringToFront();assert.equal(await readerInk(),0);
      await a.mouse.move(670,414);await a.mouse.down();await a.mouse.move(750,414,{steps:8});await a.mouse.up();
      await a.waitForFunction(()=>document.querySelector('.saved')?.textContent==='已同步');
      await u.bringToFront();
      await assert.doesNotReject(async()=>{for(let i=0;i<75;i++){
        if(await readerInk()>0)return;await u.waitForTimeout(120);
      }throw Error('Reader did not receive the stroke');});
      await a.bringToFront();await a.getByRole('button',{name:'撤销',exact:true}).click();
      await u.bringToFront();
      for(let i=0;i<75 && await readerInk()>0;i++)await u.waitForTimeout(120);
      assert.equal(await readerInk(),0);
      await u.getByRole('combobox').click();await u.getByRole('option',{name:'画板 1',exact:true}).click();
      await u.getByRole('main',{name:'无限手写画布'}).waitFor();await u.locator('.paper.ready').waitFor();
      await u.getByRole('button',{name:'画板与账户'}).click();await u.getByRole('button',{name:'退出登录'}).click();await u.getByRole('button',{name:'使用 Google 账户登录'}).waitFor();
      assert.equal((await req(u,'journal')).status(),401);
      assert.deepEqual(errors,[]);console.log(name+' login, protected endpoints, live ink, undo, read-only, board return and logout passed');
    }finally{await b.close();}
  }
}finally{await server.close();}
