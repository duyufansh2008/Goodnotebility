import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {readFile} from 'node:fs/promises';
import {chromium,webkit} from 'playwright';
import {PDFDocument} from 'pdf-lib';
import JSZip from 'jszip';
import {preview,fixtureSession} from '../fixtures/accounts.mjs';
import {workspacePath} from '../../shared/routes.ts';

// Synthetic two-point handwritten curve in an Apple binary plist.
const zip=new JSZip();
zip.file('Geometry/Session.plist',Buffer.from('YnBsaXN0MDDRAQJYJG9iamVjdHOhA9QEBQYHCAkKC1xjdXJ2ZXNjb2xvcnNfEA9jdXJ2ZXNudW1wb2ludHNcY3VydmVzcG9pbnRzW2N1cnZlc3dpZHRoRDIeFP9EAgAAAE8QEAAAQEEAAIhBAADgQQAADEJEAABAQAgLFBYfLD5LV1xhdAAAAAAAAAEBAAAAAAAAAAwAAAAAAAAAAAAAAAAAAAB5','base64'));
const sample=process.env.NOTABILITY_SAMPLE;
const data={note:sample?await readFile(sample):await zip.generateAsync({type:'nodebuffer'}),bad:Buffer.from('broken')};
async function revision(n){
  const pdf=await PDFDocument.create();
  pdf.addPage([230,320]).drawText('Test '+n);
  data.pdf=Buffer.from(await pdf.save());
}
await revision(1);
const folder='application/vnd.google-apps.folder';
const entry=(id,name)=>({id,name,mimeType:'application/octet-stream',size:String(data[id].length),
  sha256Checksum:createHash('sha256').update(data[id]).digest('hex')});
const server=await preview({build:{outDir:'dist'},preview:{host:'127.0.0.1',port:0}});
const url='http://127.0.0.1:'+server.httpServer.address().port;
const browser=await (process.env.WRITE_BROWSER==='webkit'?webkit.launch({executablePath:process.env.WRITE_WEBKIT}):chromium.launch());
try{
  const ctx=await browser.newContext({locale:'zh-CN',serviceWorkers:'block',viewport:{width:390,height:844},reducedMotion:'reduce'});
  const p=await ctx.newPage();
  p.on('pageerror',err=>console.error(err.message));
  p.setDefaultTimeout(15000);
  let prompts=0,downloads=[],account='fixture-other';
  await fixtureSession(p,url+'/write/');
  await ctx.route('https://accounts.google.com/**',r=>{
    const params=new URL(r.request().url()).searchParams;
    assert.equal(params.get('scope'),'openid https://www.googleapis.com/auth/drive.readonly');
    prompts++;
    const back=params.get('redirect_uri')+'?'+new URLSearchParams({state:params.get('state'),code:account+'.notes'});
    return r.fulfill({contentType:'text/html',body:'<meta http-equiv="refresh" content="0;url='+back.replaceAll('&','&amp;')+'">'});
  });
  await ctx.route('https://www.googleapis.com/**',async r=>{
    const req=r.request(),u=new URL(req.url());
    assert.equal(req.method(),'GET');
    assert.equal(req.headers().authorization,'Bearer fixture-person.notes');
    const headers={'Access-Control-Allow-Origin':'*'};
    if(u.searchParams.get('alt')==='media'){
      const id=u.pathname.split('/').at(-1);downloads.push(id);
      return r.fulfill({body:data[id],headers});
    }
    assert.equal(u.searchParams.get('spaces'),'drive');
    const q=u.searchParams.get('q');
    if(q.includes("name = 'Notability'"))return r.fulfill({json:{files:[{id:'rootA',name:'Notability',mimeType:folder}]},headers});
    if(q.includes("'rootA' in parents"))return r.fulfill({json:{files:[{id:'sub',mimeType:folder},entry('pdf','Lecture.pdf'),{id:'extra',name:'skip.txt'}]},headers});
    assert(q.includes("'sub' in parents"));
    if(!u.searchParams.has('pageToken'))return r.fulfill({json:{files:[entry('bad','Broken.note')],nextPageToken:'more'},headers});
    return r.fulfill({json:{files:[entry('note','Geometry.NOTE')]},headers});
  });
  await p.goto(url+workspacePath);
  const button=p.getByRole('button',{name:'同步 Notability'}),status=p.locator('.note-info');
  await button.click();
  await status.getByText('授权账户与画板账户不同').waitFor();
  assert.equal(downloads.length,0);
  account='fixture-person';
  await button.click();
  const result=async(n,k)=>{
    const message='已导入 '+n+' 份，跳过 '+k+' 份，失败 1 份';
    try{await status.getByText(message,{exact:false}).waitFor();}
    catch(e){console.log(await p.locator('body').innerText());throw e;}
  };
  await result(2,0);
  assert.equal(await p.locator('.library [data-board]').count(),3);
  assert.equal(await p.evaluate(()=>document.body.scrollWidth<=innerWidth),true);
  assert.deepEqual(downloads,['pdf','bad','note']);
  const state=await p.evaluate(async()=>{
    const request=r=>new Promise(ok=>r.onsuccess=()=>ok(r.result));
    const db=await request(indexedDB.open('miles-write-personal:fixture-person'));
    const items=await request(db.transaction('strokes').objectStore('strokes').getAll());
    db.close();
    return {strokes:items.filter(i=>i.tool==='pencil').length,docs:items.filter(i=>i.kind==='pdf').length};
  });
  if(sample)assert(state.strokes>0);else assert.equal(state.strokes,1);
  assert.equal(state.docs,1);
  await p.locator('.library [data-board]').filter({hasText:'Geometry.NOTE'}).click();
  await p.locator('canvas.paper.ready').waitFor();
  await p.getByRole('button',{name:'返回主页'}).click();
  await button.waitFor();
  await p.reload();
  await button.click();await result(0,2);
  await revision(2);
  await button.click();await result(1,1);
  assert.deepEqual(downloads,['pdf','bad','note','bad','pdf','bad']);
  assert.equal(await p.locator('.library [data-board]').count(),4);
  // Replace the corrupt backup with a valid note that carries one PDF.
  zip.file('Geometry/PDFs/original.pdf',data.pdf);
  data.bad=await zip.generateAsync({type:'nodebuffer'});
  await button.click();
  await status.getByText('已导入 1 份，跳过 2 份，失败 0 份').waitFor();
  assert.equal(await p.locator('.library [data-board]').count(),5);
  assert.equal(prompts,2);
  await p.getByRole('button',{name:'断开连接'}).click();
  await status.getByText('已断开 Notability 连接',{exact:false}).waitFor();
  assert.equal((await (await p.request.get(url+'/write/api/session')).json()).drive,false);
  console.log('Notability import, account binding, pagination, versions, disconnect passed',state);
}finally{await browser.close();await server.close();}
