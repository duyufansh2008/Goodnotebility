import assert from 'node:assert/strict';
import {chromium} from 'playwright';
import {createServer} from 'vite';

const server=await createServer({server:{host:'127.0.0.1',port:0}});
await server.listen();
const browser=await chromium.launch();
try{
  const page=await browser.newPage({serviceWorkers:'block'});
  const url=server.resolvedUrls.local[0]+'blank';
  await page.route(url,r=>r.fulfill({contentType:'text/html',body:'<!doctype html>'}));
  await page.goto(url);
  const result=await page.evaluate(async()=>{
    const {Scene}=await import('/write/src/canvas/scene.ts');
    const {boardSession}=await import('/write/src/assistant/assistant-board.ts');
    const {sheetPages}=await import('/write/src/text/sheet.ts');
    const {pageFrames}=await import('/write/src/documents/documents.ts');
    const {pageInkLayer}=await import('/write/src/documents/export-documents.ts');
    const {extract}=await import('/write/src/search/extract.ts');
    const scene=new Scene(),rows=[['Name','Score'],['Alice']];
    const sheet={id:'sheet',name:'sheet',tool:'document',x:0,y:0,rows,kind:'sheet',pages:sheetPages(rows)};
    scene.set(sheet,true);
    const session=boardSession({scene,view:{x:-10,y:-10,right:500,bottom:500},turns:new Map(),current:()=>true},'sheet');
    await session.inspect({ref:1,page:1},new AbortController().signal);
    const updated=session.edit({ref:1,change:{action:'cells',cells:[{row:2,column:2,value:'82'}]}});
    const doc={id:'pdf',name:'pdf',tool:'document',kind:'pdf',x:500,y:600,pages:[{width:200,height:100}]};
    const frame=pageFrames(doc)[0];
    const point=(x,y)=>({x:x+frame.rect.x,y:y+frame.rect.y,p:1,t:x,az:0,alt:1.57,roll:0});
    scene.set({id:'a',tool:'pencil',color:'#000000',size:8,angle:0,points:[point(20,50),point(180,50)]},true);
    scene.set({id:'b',tool:'eraser',size:24,angle:0,points:[point(100,20),point(100,80)]},true);
    const layer=pageInkLayer(scene,doc,frame);
    const alpha=x=>layer.getContext('2d').getImageData(x*layer.width/200,layer.height/2,1,1).data[3];
    const image=sheet.pages[0].image;
    let scanned=0;
    const text=await extract({...doc,kind:'text',original:'data:text/plain;base64,'+btoa('ONE TWO'),pages:[{image},{image}]},
      async()=>[{text:++scanned===1?'ONE':'TWO'}],async()=>{});
    return {row:updated.after.rows[1],before:sheet.rows[1],samples:[alpha(40),alpha(100),alpha(160)],
      pages:text.filter(r=>r.text.includes('TWO')).map(r=>r.page)};
  });
  assert.deepEqual(result,{row:['Alice','82'],before:['Alice'],samples:[255,0,255],pages:[2]});
  console.log('Blank sheet cells, default PDF ink and erasures, and multipage text indexing passed.');
}finally{
  await browser.close();
  await server.close();
}
