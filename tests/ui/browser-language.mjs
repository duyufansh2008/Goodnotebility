import assert from 'node:assert/strict';
import {chromium,webkit} from 'playwright';
import {preview,enter,installPaperReader} from '../fixtures/accounts.mjs';
import {preferredLanguage,requestLanguage} from '../../shared/language.ts';
import {releaseNotes,releasePrefix} from '../../shared/releases.ts';
import {initializeWorkerLanguage} from '../../src/locales/i18n.ts';
import {displayedText} from '../../src/locales/journal-language.ts';
import {journalMessages} from '../../src/locales/journal.ts';
import {frame} from '../fixtures/chatkit-events.mjs';

assert.equal(preferredLanguage(['fr-CA','zh-HK','en-US']),'zh-Hant');
assert.equal(preferredLanguage(['zh-Hans-TW']),'zh-Hans');
assert.equal(preferredLanguage(['zh-Hant-CN']),'zh-Hant');
assert.equal(preferredLanguage(['invalid_tag','zh-SG']),'zh-Hans');
assert.equal(preferredLanguage(['ja','de']),'en');
assert.equal(requestLanguage('en','zh-TW'),'en');
assert.equal(requestLanguage(null,'en;q=0.8,zh-CN;q=0,zh-HK;q=0.9'),'zh-Hant');
for(const item of releaseNotes())assert(journalMessages[item.id.slice(releasePrefix.length)]?.every(Boolean));

// WorkerNavigator can report the OS language even when the page prefers another one.
const journalTitle=releaseNotes()[0];
for(const [lang,title] of [['zh-Hant','畫布更新記錄'],['zh-Hans','画布更新记录'],['en','Canvas release notes']]){
  initializeWorkerLanguage(lang);
  assert.equal(displayedText(journalTitle),title);
  assert.equal(displayedText({...journalTitle,text:'An edited note · 筆記'}),'An edited note · 筆記');
}

const cases=[
  ['en-GB','en','Open your boards','Pencil','Board 1','Settings','View release notes','Release notes','Chat history','No conversations yet','Tap to flip'],
  ['zh-TW','zh-Hant','開啟你的畫板','鉛筆','畫板 1','設定','查看更新日誌','更新日誌','歷史對話','暫無歷史對話','輕點翻面'],
  ['zh-CN','zh-Hans','打开你的画板','铅笔','画板 1','设置','查看更新日志','更新日志','历史对话','暂无历史对话','轻点翻面'],
];
const server=await preview({preview:{host:'127.0.0.1',port:0}});
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/';
const userText='Notebook A · 圆周率與 π';
try{
  for(const engine of (process.env.WRITE_ENGINES || 'chromium,webkit').split(',')){
    const browser=await ({chromium,webkit})[engine].launch(engine==='webkit'?{executablePath:process.env.WRITE_WEBKIT}:{});
    try{
      for(const [locale,language,login,pencil,board,settings,viewNotes,notes,history,empty,hint] of cases){
        const page=await browser.newPage({locale,viewport:{width:390,height:744},reducedMotion:'reduce',serviceWorkers:'block'});
        const errors=[];page.on('pageerror',err=>errors.push(err.message));
        try{
          await installPaperReader(page);
          await page.goto(url+'open.html');
          await page.getByRole('heading',{name:login,exact:true}).waitFor();
          assert.equal(await page.locator('html').getAttribute('lang'),language);
          const manifest=await page.locator('link[rel=manifest]').getAttribute('href');
          assert.equal((await (await page.request.get(new URL(manifest,url).href)).json()).lang,language);
          await page.addInitScript(()=>localStorage.setItem('miles-write-ai-naming:fixture-person','yes'));
          await enter(page,url);
          await page.getByRole('button',{name:pencil,exact:true}).waitFor();
          const picker=page.getByRole('combobox');
          assert((await picker.innerText()).includes(board));
          const docTitle=await page.title();
          await page.getByRole('button',{name:settings,exact:true}).click();
          await page.getByRole('main',{name:settings,exact:true}).waitFor();
          await page.getByRole('button',{name:viewNotes,exact:true}).click();
          await page.getByRole('main',{name:notes,exact:true}).waitFor();
          assert.notEqual(await page.title(),docTitle);
          const label=picker.locator('[data-slot=select-value]');
          await label.filter({hasText:settings}).waitFor();
          assert(await label.evaluate(el=>el.scrollWidth<=el.clientWidth+1));
          await picker.click();await page.getByRole('option',{name:board,exact:true}).click();
          await page.locator('.paper.ready').waitFor();assert.equal(await page.title(),docTitle);
          // The app keeps an authored name and the model's actual text verbatim in every locale.
          await page.route('**/api/name',route=>route.fulfill({json:{board:userText,file:'',summary:''}}));
          await page.route('**/api/ask',route=>route.fulfill({contentType:'text/event-stream',
            body:frame('delta',userText+'\n\n```openui\nroot = Flashcard("A", "B")\n```')+frame('done')}));
          await page.getByRole('button',{name:locale==='en-GB'?'Search · Ask the canvas tutor':locale==='zh-TW'?'搜尋 · 詢問畫布助教':'搜索 · 询问画布助教'}).click();
          const chat=page.locator('.assistant-frame[data-stage=ready]');
          const historyButton=chat.getByRole('button',{name:history,exact:true});
          assert(await historyButton.evaluate(el=>el.scrollWidth<=el.clientWidth+1));
          await historyButton.click();
          await chat.getByText(empty,{exact:true}).waitFor();
          await chat.locator('.history-toggle').click();
          const ask=page.waitForRequest(r=>r.url().endsWith('/api/ask'));
          await chat.locator('textarea').fill(userText);await chat.locator('textarea').press('Enter');
          assert.equal((await ask).postDataJSON().language,language);
          await chat.locator('.answer').getByText(userText,{exact:true}).waitFor();
          await chat.getByText(hint,{exact:true}).waitFor();
          const name=page.waitForRequest(r=>r.url().endsWith('/api/name'));
          await chat.locator('.actions .read').first().click();
          assert.equal((await name).postDataJSON().language,language);
          await page.waitForFunction(text=>document.querySelector('[role=combobox]')?.textContent.includes(text),userText);
          assert.deepEqual(errors,[]);console.log(engine,locale,'login, manifest, journal navigation, history, flashcard, answer and naming passed');
        }finally{await page.close();}
      }
    }finally{await browser.close();}
  }
}finally{await server.close();}
