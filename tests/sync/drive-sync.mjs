import assert from 'node:assert/strict';
import {chromium,webkit} from 'playwright';
import {preview,fixtureAdminEmail,fixtureSession} from '../fixtures/accounts.mjs';
import {readFile} from 'node:fs/promises';
const server=await preview({build:{outDir:process.env.WRITE_BASE_DIST || 'dist'},preview:{host:'127.0.0.1',port:0}},fixtureAdminEmail);
const origin='http://127.0.0.1:'+server.httpServer.address().port,url=origin+'/write/';
const name=process.env.WRITE_BROWSER || 'chromium';
const browser=await ({chromium,webkit})[name].launch(name==='webkit'?{executablePath:process.env.WRITE_WEBKIT}:{});
const files=[],sessions=new Map();
async function device(subject,loginGrant='drive'){
  const ctx=await browser.newContext({locale:'zh-CN',serviceWorkers:'block',viewport:{width:900,height:700},reducedMotion:'reduce'});
  const p=await ctx.newPage();p.setDefaultTimeout(18000);
  p.on('pageerror',e=>console.error('page error',e.message));
  let names=0;
  await ctx.route('**/write/api/name',async r=>{names++;await r.fulfill({json:{board:'几何练习',file:'',summary:''}});});
  await ctx.route('https://accounts.google.com/**',r=>{
    const u=new URL(r.request().url()),s=u.searchParams.get('scope');
    assert.equal(u.searchParams.get('code_challenge_method'),'S256');
    const isLogin=s.startsWith('openid email ');
    assert.equal(s,(isLogin?'openid email ':'openid ')+'https://www.googleapis.com/auth/drive.appdata');
    assert.equal(u.searchParams.get('access_type'),'offline');
    const code=subject+'.'+(isLogin?loginGrant:'drive');
    const callback=u.searchParams.get('redirect_uri')+'?'+new URLSearchParams({state:u.searchParams.get('state'),code});
    return r.fulfill({contentType:'text/html',body:'<meta http-equiv="refresh" content="0;url='+callback.replaceAll('&','&amp;')+'">'});
  });
  await ctx.route('https://www.googleapis.com/**',async r=>{
    const q=r.request(),u=new URL(q.url()),path=u.pathname;
    const reply=opts=>r.fulfill({...opts,headers:{'Access-Control-Allow-Origin':origin,'Access-Control-Expose-Headers':'Location',...opts.headers}});
    assert.equal(q.headers().authorization,'Bearer '+subject+'.drive');
    if(path.endsWith('startPageToken'))return reply({json:{startPageToken:String(files.length)}});
    if(path==='/drive/v3/files'){assert.equal(u.searchParams.get('spaces'),'appDataFolder');return reply({json:{files:files.filter(f=>f.owner===subject)}});}
    if(path==='/drive/v3/changes')return reply({json:{changes:files.slice(Number(u.searchParams.get('pageToken'))).filter(f=>f.owner===subject).map(file=>({file})),newStartPageToken:String(files.length)}});
    if(path==='/upload/drive/v3/files'){
      const m=q.postDataJSON();assert.deepEqual(m.parents,['appDataFolder']);assert.equal(u.searchParams.get('uploadType'),'resumable');
      const id=String(sessions.size+1);sessions.set(id,m);return reply({status:200,contentType:'text/plain',body:'',headers:{Location:'https://www.googleapis.com/upload-session/'+id,'Access-Control-Expose-Headers':'Location'}});
    }
    const id=path.split('/').at(-1);
    if(path.startsWith('/upload-session/')){
      const m=sessions.get(id),body=q.postDataJSON();assert(m);assert.equal(body?.format,'miles-write-drive','uploaded JSON batch');
      files.push({id,name:m.name,owner:subject,body});
      return reply({json:{id}});
    }
    assert(path.startsWith('/drive/v3/files/'));const f=files.find(x=>x.id===id && x.owner===subject);assert(f);return reply({json:f.body});
  });
  async function login(){
    await p.goto(new URL('open.html',url).href);assert.equal(await p.locator('input').count(),0);
    await p.getByRole('button',{name:'使用 Google 账户登录'}).click();
    const tutorial=p.getByRole('button',{name:'跳过教程',exact:true});
    await p.waitForURL('**/write/open.html*');
    await p.locator('.library [data-board]').first().click();
    const paper=p.locator('main[aria-label="无限手写画布"] canvas.paper.ready');
    await tutorial.or(paper).first().waitFor();
    if(await tutorial.isVisible())await tutorial.click();
    await paper.waitFor();
  }
  await login();
  const button=n=>p.getByRole('button',{name:n,exact:true});
  async function settings(section='账户'){
    const heading=p.getByRole('heading',{name:'设置',exact:true});
    if(!await heading.isVisible())await button('设置').click();
    await heading.waitFor();
    await button(section).click();
  }
  async function enable(){
    await settings();await p.getByRole('switch',{name:'Google Drive 自动同步'}).click();
    await button('同意并授权 Google Drive').click();
    await p.waitForURL('**/write/settings.html#account');
    await button('返回主页').click();await p.locator('.library [data-board]').first().click();await synced();
  }
  async function synced(){
    try{await p.waitForFunction(()=>document.querySelector('.account-save-status,.library-sync')?.textContent.includes('已同步到 Google Drive'));}
    catch(e){throw Error('Sync state: '+await p.locator('body').innerText()+'; '+JSON.stringify(await p.evaluate(()=>({enabled:localStorage.getItem('miles-write-drive-enabled:'+JSON.parse(localStorage.getItem('miles-write-google-session'))?.subject),drive:JSON.parse(localStorage.getItem('miles-write-google-session'))?.drive}))),{cause:e});}
  }
  async function exportBoard(){
    if(await button('返回画板').isVisible())await button('返回画板').click();
    await button('文档').click();const wait=p.waitForEvent('download');
    await p.getByRole('menuitem',{name:'导出整个画布',exact:true}).click();
    return JSON.parse(await readFile(await (await wait).path()));
  }
  return {ctx,p,button,login,settings,enable,synced,exportBoard,names:()=>names};
}
try{
  const a=await device('fixture-owner');
  await a.synced();
  await a.settings();
  assert.equal(await a.p.getByRole('switch',{name:'Google Drive 自动同步'}).getAttribute('aria-checked'),'true');
  const naming=a.p.getByRole('switch',{name:'AI 自动命名'});
  assert.equal(await naming.getAttribute('aria-checked'),'false');
  await naming.click();
  await a.button('返回画板').click();
  const local={id:'math-text',tool:'text',text:'三角形面积练习',size:18,x:110,y:100,width:240,color:'#222222'};
  const input=a.p.getByLabel('导入本机文件',{exact:true});
  await input.setInputFiles({name:'math.mileswrite',mimeType:'application/json',buffer:Buffer.from(JSON.stringify({format:'miles-write',version:2,strokes:[local]}))});
  // Imported board files are already editable. Add actual writing to request its first title.
  await a.p.mouse.move(200,230);await a.p.mouse.down();await a.p.mouse.move(255,260,{steps:6});await a.p.mouse.up();
  await a.p.getByRole('combobox').getByText('几何练习',{exact:true}).waitFor();assert.equal(a.names(),1);
  await a.settings('画板');await a.button('重命名「几何练习」').click();await a.p.getByRole('textbox',{name:'画板名称',exact:true}).fill('我的数学课');await a.button('保存名称').click();
  await a.p.getByText('我的数学课',{exact:true}).waitFor();
  await a.button('返回画板').click();
  await a.p.getByRole('combobox').getByText('我的数学课',{exact:true}).waitFor();
  await input.setInputFiles({name:'lesson.txt',mimeType:'text/plain',buffer:Buffer.from('geometry worksheet')});
  await a.p.locator('img[alt="lesson.txt · 1"]').waitFor();
  await a.synced();
  const b=await device('fixture-owner','existing');
  await b.synced();
  await b.p.getByRole('combobox').getByText('我的数学课',{exact:true}).waitFor();
  const recovered=(await b.exportBoard()).strokes;
  assert.equal(Buffer.from(recovered.find(i=>i.name==='lesson.txt').original.split(',')[1],'base64').toString(),'geometry worksheet');
  assert.deepEqual(recovered,(await a.exportBoard()).strokes);assert.equal(b.names(),0);
  await b.ctx.setOffline(true);
  await b.p.mouse.move(300,230);await b.p.mouse.down();await b.p.mouse.move(344,261,{steps:6});await b.p.mouse.up();
  const offline=(await b.exportBoard()).strokes;assert(offline.length>=3);
  await b.ctx.setOffline(false);await b.synced();
  await a.p.evaluate(()=>window.dispatchEvent(new Event('focus')));await a.synced();assert.deepEqual((await a.exportBoard()).strokes,offline);
  await Promise.all([a.ctx.setOffline(true),b.ctx.setOffline(true)]);
  for(const d of [a,b]){
    await d.p.mouse.move(400,270);await d.p.mouse.down();await d.p.mouse.move(440,313,{steps:5});await d.p.mouse.up();
    assert.equal((await d.exportBoard()).strokes.length,offline.length+1);
  }
  await Promise.all([a.ctx.setOffline(false),b.ctx.setOffline(false)]);
  await Promise.all([a.synced(),b.synced()]);
  for(const d of [a,b]){await d.p.evaluate(()=>window.dispatchEvent(new Event('focus')));await d.synced();}
  const combined=(await a.exportBoard()).strokes;
  assert.equal(combined.length,offline.length+2);
  assert.deepEqual((await b.exportBoard()).strokes,combined);
  assert.equal(a.names(),1);assert.equal(b.names(),0);
  const reject=await b.p.request.post(url+'api/drive-token',{headers:{Origin:origin,'X-Write-Subject':'owner-b'}});
  assert.equal(reject.status(),403);
  await fixtureSession(b.p,url,'owner-b');await b.p.reload();
  await b.p.locator('.library [data-board]').first().click();await b.p.locator('canvas.paper.ready').waitFor();
  assert.deepEqual((await b.exportBoard()).strokes,[]);assert.equal(await b.p.getByRole('combobox').innerText(),'画板 1');
  // Unbound pre-login boards need a separate, account-specific confirmation.
  await b.p.evaluate(async item=>{
    const q=indexedDB.open('miles-write-notebook',1);q.onupgradeneeded=()=>q.result.createObjectStore('strokes',{keyPath:'id'});
    await new Promise((resolve,reject)=>{q.onsuccess=resolve;q.onerror=reject;});
    const tx=q.result.transaction('strokes','readwrite');tx.objectStore('strokes').put({...item,id:'legacy',text:'legacy material'});
    await new Promise(resolve=>tx.oncomplete=resolve);q.result.close();
  },local);
  await b.p.reload();await b.p.locator('canvas.paper.ready').waitFor();await b.settings();
  await b.button('取回本机旧画板').click();
  assert(!files.some(f=>JSON.stringify(f.body).includes('legacy material')));
  await b.button('确认归入当前账户').click();await b.p.getByRole('combobox').getByText('画板 2',{exact:true}).waitFor();
  assert((await b.exportBoard()).strokes.some(i=>i.text==='legacy material'));
  assert(!files.some(f=>JSON.stringify(f.body).includes('legacy material')));
  await fixtureSession(b.p,url,'owner-c');await b.p.reload();
  await b.p.locator('.library [data-board]').first().click();await b.p.locator('canvas.paper.ready').waitFor();await b.settings();
  assert.equal(await b.button('取回本机旧画板').count(),0);
  assert.equal((await b.p.request.patch(url+'api/journal',{headers:{Origin:origin},data:{changes:[]}})).status(),403);
  // The browser stays local if Google only grants identity, including a repeat login for a
  // subject with a previously saved grant. An explicit enable can reconnect from Settings.
  const c=await device('fixture-owner','login');
  await c.settings();
  assert.equal(await c.p.getByRole('switch',{name:'Google Drive 自动同步'}).getAttribute('aria-checked'),'false');
  await c.p.getByText('尚未获得 Drive 权限',{exact:true}).waitFor();
  await c.p.reload();
  assert.equal(await c.p.getByRole('switch',{name:'Google Drive 自动同步'}).getAttribute('aria-checked'),'false');
  await c.enable();
  await c.ctx.close();

  // An explicit local choice to turn off sync survives signing in again.
  await a.settings();
  const revoked=a.p.waitForResponse(res=>res.url().endsWith('/drive-token') && res.request().method()==='DELETE');
  await a.p.getByRole('switch',{name:'Google Drive 自动同步'}).click();
  assert.equal((await revoked).status(),200);
  await a.p.getByText('同步已关闭，服务器已移除同步凭据',{exact:true}).waitFor();
  await a.button('退出登录').click();
  await a.p.getByRole('link',{name:'Open the web app'}).waitFor();
  await a.login();
  await a.settings();
  assert.equal(await a.p.getByRole('switch',{name:'Google Drive 自动同步'}).getAttribute('aria-checked'),'false');
  // A fresh Google login granted Drive again. Do not display the previous confirmation.
  await a.p.getByText('同步已关闭',{exact:true}).waitFor();
  await a.enable();
  await a.settings('画板');
  await a.button('新建画板').click();
  await a.p.getByRole('combobox').getByText('画板 2',{exact:true}).waitFor();
  await a.synced();
  const d=await device('fixture-owner','existing');
  await d.synced();
  await d.p.getByRole('combobox').click();
  await d.p.getByRole('option',{name:'画板 2',exact:true}).waitFor();
  await d.p.keyboard.press('Escape');
  await d.p.getByRole('combobox').getByText('我的数学课',{exact:true}).waitFor();
  const extraTab=await d.ctx.newPage();
  await extraTab.goto(url+'open.html');await extraTab.locator('.library [data-board]').first().click();
  await extraTab.getByRole('combobox').getByText('我的数学课',{exact:true}).waitFor();

  await a.settings('画板');
  await a.button('重命名「我的数学课」').click();
  await a.p.getByRole('textbox',{name:'画板名称',exact:true}).fill('旧笔记');
  await a.button('保存名称').click();
  await a.p.getByText('旧笔记',{exact:true}).waitFor();
  await a.button('删除「旧笔记」').click();
  const dialog=a.p.getByRole('alertdialog',{name:'删除「旧笔记」？'});
  await dialog.getByRole('button',{name:'取消',exact:true}).click();
  await a.p.getByText('旧笔记',{exact:true}).waitFor();

  await d.ctx.setOffline(true);
  await d.p.mouse.move(330,270);await d.p.mouse.down();await d.p.mouse.move(385,303,{steps:5});await d.p.mouse.up();
  assert.equal((await d.exportBoard()).strokes.length,combined.length+1);
  await a.button('删除「旧笔记」').click();
  await dialog.getByRole('button',{name:'删除画板',exact:true}).click();
  await a.p.getByText('旧笔记',{exact:true}).waitFor({state:'detached'});
  await a.button('返回画板').click();
  await a.synced();
  assert(files.some(f=>f.body.changes.some(c=>c.key[0]==='home' && c.key[1]==='' && c.value?.deleted===true)));

  await d.ctx.setOffline(false);
  await d.p.getByText(/恢复副本仅存本机/).first().waitFor();
  for(const page of [d.p,extraTab]){
    await page.getByRole('combobox').getByText(/本机恢复副本/).waitFor();
    await page.getByRole('combobox').click();
    assert.equal(await page.getByRole('option',{name:'旧笔记',exact:true}).count(),0);
    await page.keyboard.press('Escape');
  }
  assert.equal((await d.exportBoard()).strokes.length,combined.length+1);
  await d.ctx.close();

  // Deleting the last board leaves an account in Settings. Reloading does not recreate home.
  await b.settings('画板');
  await b.button('删除「画板 1」').click();
  await b.p.getByRole('alertdialog').getByRole('button',{name:'删除画板',exact:true}).click();
  await b.p.getByText('还没有画板',{exact:true}).waitFor();
  await b.p.reload();
  await b.p.getByText('还没有画板',{exact:true}).waitFor();
  assert.equal(await b.button('返回画板').count(),0);
  await b.button('新建画板').click();
  await b.p.getByRole('combobox').getByText('画板 2',{exact:true}).waitFor();

  // Replaying Drive batches on a fresh browser keeps the deleted board out of the list.
  const fresh=await device('fixture-owner','existing');
  await fresh.synced();await fresh.settings('画板');
  await fresh.p.locator('.settings-board-name strong').getByText('画板 2',{exact:true}).waitFor();
  assert.deepEqual(await fresh.p.locator('.settings-board-name strong').allTextContents(),['画板 2']);
  await fresh.ctx.close();
  console.log(name,'Drive consent on login, default sync, declined consent, persistent opt-out, cross-device restore, offline catchup, per-board rename and deletion, and account isolation passed');
}finally{await browser.close();await server.close();}
