import assert from 'node:assert/strict';
import {chromium,webkit} from 'playwright';
import {enter,installPaperReader,preview} from '../fixtures/accounts.mjs';

const routes=[
  ['Privacy','隐私权政策','Privacy Policy','Privacy/board.html?lang=zh-Hans'],
  ['Privacy/public','服务条款','Terms of Service','Privacy/public'],
];
const live=process.env.WRITE_PUBLIC_URL;
const server=live?undefined:await preview({preview:{host:'127.0.0.1',port:0}});
const base=live || 'http://127.0.0.1:'+server.httpServer.address().port+'/write/';

async function editTitle(page){
  const select=page.getByRole('button',{name:'选择对象',exact:true});
  if(await select.getAttribute('aria-pressed')!=='true')await select.click();
  await page.keyboard.press('ArrowRight');
  await page.keyboard.press('Enter');
  const editor=page.getByRole('textbox',{name:'编辑画布文字'});
  await editor.waitFor();
  return editor;
}

try{
  for(const engine of (process.env.WRITE_ENGINES || 'chromium,webkit').split(',')){
    const browser=await ({chromium,webkit})[engine].launch(engine==='webkit'?{executablePath:process.env.WRITE_WEBKIT}:{});
    try{
      const context=await browser.newContext({locale:'zh-CN',viewport:{width:390,height:744},reducedMotion:'reduce',serviceWorkers:'block'});
      const page=await context.newPage();
      await page.goto(base);
      for(const [path,title] of routes){
        assert.equal(await page.getByRole('link',{name:title,exact:true}).getAttribute('href'),'/write/'+path);
      }
      if(!live){
        await enter(page,base);
        await page.getByRole('button',{name:'设置',exact:true}).click();
        await page.getByRole('button',{name:'账户',exact:true}).click();
        for(const [path,title] of routes){
          assert.equal(await page.getByRole('link',{name:title,exact:true}).getAttribute('href'),'/write/'+path);
        }
        const journal=await page.request.get(new URL('api/journal',base).href);
        assert.match(await journal.text(),/2026-12-11-privacy-details-title/);
      }
      await context.close();

      const visitor=await browser.newContext({locale:'zh-CN',viewport:{width:390,height:744},reducedMotion:'reduce',serviceWorkers:'block'});
      const first=await visitor.newPage(),second=await visitor.newPage();
      await installPaperReader(first);
      await first.addInitScript(()=>{
        window.samplePolicyInk=async()=>{
          await window.paperSettled();
          const paper=document.querySelector('canvas.paper');
          const factor=paper.width/paper.clientWidth;
          return window.paperPixels(paper).getImageData(Math.round(10*factor),Math.round(280*factor),1,1).data[3];
        };
      });
      const errors=[],requests=[];
      first.on('pageerror',error=>errors.push(error.message));
      first.on('request',request=>{
        if(request.method()!=='GET' || request.url().includes('/api/'))requests.push(request.url());
      });
      for(const [path,title,,boardPath] of routes){
        const url=new URL(boardPath,base).href;
        const response=await first.goto(url);
        assert.equal(response.status(),200);
        assert.match(await response.text(),new RegExp('<h1>'+title+'</h1>'));
        assert.equal(await first.title(),title+' · Goodnotebility');
        await first.getByRole('main',{name:title,exact:true}).waitFor();
        await first.getByText(/改动仅自己可见/).waitFor();
        await first.getByRole('button',{name:'铅笔',exact:true}).waitFor();
        const pixel=()=>first.evaluate(()=>window.samplePolicyInk());
        const before=await pixel();
        await first.mouse.move(10,248);await first.mouse.down();
        await first.mouse.move(10,310,{steps:12});await first.mouse.up();
        await first.waitForFunction(async previous=>await window.samplePolicyInk()>previous,before);

        const editor=await editTitle(first);
        assert.equal(await editor.inputValue(),title);
        await editor.fill('仅在当前标签页的改动');
        await editor.press('Control+Enter');
        await first.getByText('已选择文字：仅在当前标签页的改动',{exact:true}).waitFor();
        await second.goto(url);
        assert.equal(await (await editTitle(second)).inputValue(),title);
        const unchanged=await first.evaluate(async()=>({
          local:localStorage.length,session:sessionStorage.length,caches:(await caches.keys()).length,
          databases:indexedDB.databases?(await indexedDB.databases()).length:0,
        }));
        assert.deepEqual(unchanged,{local:0,session:0,caches:0,databases:0});
        await first.reload();
        await first.locator('canvas.paper.ready').waitFor();
        assert.equal(await pixel(),before);
        const reset=await editTitle(first);
        assert.equal(await reset.inputValue(),title);
        await reset.fill('返回页面也会恢复原文');
        await reset.press('Control+Enter');
        const other=routes.find(([route])=>route!==path);
        await first.getByRole('link',{name:other[1],exact:true}).click();
        if(other[0]==='Privacy')await first.getByRole('heading',{name:'Privacy Policy',exact:true}).waitFor();
        else await first.getByRole('main',{name:other[1],exact:true}).waitFor();
        await first.goBack();
        assert.equal(await (await editTitle(first)).inputValue(),title);
      }
      assert.deepEqual(requests,[]);
      assert.deepEqual(errors,[]);
      await visitor.close();

      const reader=await browser.newPage({javaScriptEnabled:false});
      const privacy=await reader.goto(new URL('Privacy',base).href);
      assert.equal(privacy.status(),200);
      const scripts=await reader.locator('script[src^="/write/"]').evaluateAll(all=>all.map(script=>script.getAttribute('src')));
      assert(scripts.every(src=>/^\/write\/(?:assets\/appearance-[a-f0-9]+|appearance)\.js$/.test(src)));
      assert.equal(await reader.locator('.privacy-document section').count(),9);
      await reader.getByRole('heading',{name:'Rendering performance testing',exact:true}).waitFor();
      assert.equal(await reader.locator('link[rel=canonical]').getAttribute('href'),'https://miles.bar/write/Privacy');
      const text=await reader.locator('.privacy-document').innerText();
      for(const detail of ['openid','drive.appdata','appDataFolder','AES-256-GCM','Limited Use','To-Tokens','delete its hidden app data']){
        assert.ok(text.includes(detail),detail);
      }
      await reader.getByRole('link',{name:'Manage Google third-party connections',exact:true}).waitFor({state:'visible'});
      await reader.getByRole('link',{name:'繁體中文',exact:true}).click();
      assert.equal(await reader.locator('html').getAttribute('lang'),'zh-Hant');
      await reader.getByRole('heading',{name:'隱私權政策',exact:true}).waitFor({state:'visible'});
      await reader.getByRole('link',{name:'简体中文',exact:true}).click();
      await reader.getByRole('heading',{name:'隐私权政策',exact:true}).waitFor({state:'visible'});
      await reader.getByRole('link',{name:'服务条款',exact:true}).click();
      await reader.getByRole('heading',{name:'服务条款',exact:true}).waitFor({state:'visible'});
      await reader.close();
      const english=await browser.newPage({locale:'en-GB',serviceWorkers:'block'});
      for(const [path,,title] of routes){
        await english.goto(new URL(path,base).href);
        if(path==='Privacy')await english.getByRole('link',{name:'Open in the board',exact:true}).click();
        await english.getByRole('main',{name:title,exact:true}).waitFor();
        assert.equal(await english.title(),title+' · Goodnotebility');
      }
      await english.close();
      console.log(engine,'public links, editable text and ink, tab isolation, reload, back navigation, static reading and English passed');
    }finally{await browser.close();}
  }
}finally{if(server)await server.close();}
