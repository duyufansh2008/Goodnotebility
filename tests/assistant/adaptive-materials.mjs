import assert from 'node:assert/strict';
import {PDFDocument} from 'pdf-lib';
import {chromium} from 'playwright';
import {createServer} from 'vite';

const pdf=await PDFDocument.create();
for(let n=1;n<=200;n++)pdf.addPage([240,160]).drawText('Page '+n,{x:25,y:80});
const original=await pdf.saveAsBase64({dataUri:true});
const server=await createServer({server:{host:'127.0.0.1',port:0}});
await server.listen();
const browser=await chromium.launch();
try{
  const page=await browser.newPage({serviceWorkers:'block'});
  const url=server.resolvedUrls.local[0]+'blank';
  await page.route(url,r=>r.fulfill({contentType:'text/html',body:'<!doctype html>'}));
  await page.goto(url);
  const result=await page.evaluate(async original=>{
    const {Scene}=await import('/write/src/canvas/scene.ts');
    const {boardSession,tutorBody}=await import('/write/src/assistant/assistant-board.ts');
    const scene=new Scene(),signal=new AbortController().signal;
    const base={tool:'document',x:0,y:0,pages:[{width:240,height:160}]};
    const recording={...base,id:'voice-n1',kind:'recording',name:'Lesson',original:'SECRET_AUDIO',
      voice:{rows:[{time:90,text:'TRANSCRIPT_1'.repeat(350)},{time:188,text:'TRANSCRIPT_2'.repeat(320)}],summary:[{time:0,text:'PRIVATE_SUMMARY'}]}};
    scene.set(recording,true);
    scene.set({...recording,id:'voice-n2',name:'Lab',voice:{rows:[]}},true);
    scene.set({...base,id:'doc1',name:'Workbook',kind:'pdf',pages:Array(200).fill(base.pages[0]),original},true);
    for(let n=0;n<110;n++)scene.set({...base,id:'i'+n,name:'Picture '+n,kind:'image'},true);
    const session=boardSession({scene,view:{x:0,y:0,right:520,bottom:440},turns:new Map(),current:()=>true});
    const {input}=session;
    const index=JSON.stringify(input);
    const read=async(kind,page)=>session.inspect({ref:input.items.find(i=>i.kind===kind).ref,page},signal);
    const refused=async(kind,page)=>{try{await read(kind,page);return false;}catch{return true;}};
    const locked=await refused('audio_locked',1);
    for(const n of [5,190,2])await read('pdf',n);
    const duplicate=await refused('pdf',5);
    await read('recording',2);
    const payload=await tutorBody({board:input},signal);
    let sizeRejected=false;
    try{await tutorBody({board:input,question:'强'.repeat(2*1024*1024)},signal);}catch{sizeRejected=true;}
    const canvas=document.createElement('canvas');canvas.width=canvas.height=1200;
    const ctx=canvas.getContext('2d');
    ctx.fillStyle="white";ctx.fillRect(0,0,1200,1200);ctx.fillStyle="black";
    for(let y=0;y<1200;y+=5)ctx.fillRect(0,y,1200,2);
    const image=canvas.toDataURL('image/jpeg',.95);
    const board={reads:[{ref:1,page:1,image}]};
    const compact=await tutorBody({board,padding:'x'.repeat(5*1024*1024-image.length)},signal);
    const compressed=compact.length<=5*1024*1024 && board.reads[0].image.length<image.length;
    return {index,payload,locked,duplicate,sizeRejected,compressed,sources:session.sources};
  },original);
  const index=JSON.parse(result.index);
  assert.equal(index.total,113);assert.equal(index.items.length,113);
  assert.equal(index.items.find(i=>i.kind==='pdf').pages,200);
  assert.equal(index.items.find(i=>i.kind==='recording').pages,2);
  assert(!/TRANSCRIPT_|SECRET_AUDIO|PRIVATE_SUMMARY|data:/.test(result.index));
  assert(!/TRANSCRIPT_1|SECRET_AUDIO|PRIVATE_SUMMARY|application\/pdf/.test(result.payload));
  const {reads}=JSON.parse(result.payload).board;
  assert.deepEqual(reads.map(r=>r.page),[5,190,2,2]);
  assert.equal(new Set(reads.slice(0,3).map(r=>r.image)).size,3);
  assert.match(reads[3].text,/^3:08 TRANSCRIPT_2/);
  assert.equal(result.sources[3].page,1);assert.match(result.sources[3].label,/3:08/);
  assert(result.locked && result.duplicate && result.sizeRejected && result.compressed);
  console.log('Full index, selective 200-page PDF and recording reads, duplicates and request size passed');
}finally{await browser.close();await server.close();}
