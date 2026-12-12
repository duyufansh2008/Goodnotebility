import assert from 'node:assert/strict';
import {chromium} from 'playwright';
import {fixtureSession,preview} from './accounts.mjs';
const server=await preview({preview:{host:'127.0.0.1',port:0}});
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/';
const b=await chromium.launch();
try{
  const p=await b.newPage({locale:'zh-CN',reducedMotion:'reduce'});
  const loads=[];
  let fail=true;
  p.context().on('request',r=>{
    if(r.url().includes('/search-'))loads.push(r.url().split('/').at(-1));
  });
  await p.context().route('**/search-v1/small.onnx',r=>fail?r.abort():r.continue());
  await fixtureSession(p,url);
  await p.goto(url+'settings.html#search');
  await p.evaluate(async()=>{await navigator.serviceWorker.ready;});
  await p.waitForFunction(()=>!!navigator.serviceWorker.controller);
  await p.evaluate(async()=>{
    const channel=new MessageChannel();
    const done=new Promise(resolve=>channel.port1.onmessage=resolve);
    navigator.serviceWorker.controller.postMessage({offline:'full'},[channel.port2]);
    await done;
  });
  assert.deepEqual(loads,[]);
  const section=p.locator('[data-section=search]');
  const toggle=section.getByRole('switch');
  await toggle.click();
  await section.getByText(/无法准备识别文件/).waitFor();
  fail=false;
  await section.getByRole('button',{name:'重试',exact:true}).click();
  const ready=section.getByText(/本机索引已更新/);
  await ready.waitFor();
  assert(!loads.includes('medium.onnx'));
  await section.getByRole('combobox').click();
  await p.getByRole('option',{name:'高精度'}).click();
  await p.waitForFunction(()=>document.querySelector('.model-progress')?.value!==100);
  await ready.waitFor();
  assert(loads.includes('medium.onnx'));
  assert.equal(await p.evaluate(()=>localStorage.getItem('miles-write-search:fixture-person')),'medium');
  await fixtureSession(p,url,'new-owner');
  const count=loads.length;
  await p.reload();
  await section.getByRole('button',{name:'清除本机搜索索引',exact:true}).waitFor();
  assert.equal(loads.length,count);
  console.log('No implicit download, retry after interruption, Medium and separate account OK',loads.length);
}finally{await b.close();await server.close();}
