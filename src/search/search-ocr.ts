import type {Operation,Reply,Row} from './types';
import type {Box} from '../ink/ink';
import {lines,renderLine} from './lines';

type Ort=typeof import('onnxruntime-web');
type Session=import('onnxruntime-web').InferenceSession;
let ort:Ort,rec:Session,det:Session,dict:string[];
const root=new URL('/write/search-v1/',location.origin);
function send(reply:Reply){self.postMessage(reply);}
async function digest(data:Uint8Array<ArrayBuffer>){
  const hash=await crypto.subtle.digest('SHA-256',data);
  return Array.from(new Uint8Array(hash),b=>b.toString(16).padStart(2,'0')).join('');
}
async function init(id:number,task:Extract<Operation,{op:'init'}>){
  const adapter=task.gpu?await navigator.gpu?.requestAdapter().catch(()=>null):null;
  const gpu=!!adapter && !adapter.info?.isFallbackAdapter && !/swiftshader/i.test(adapter.info?.description??'');
  const mode=gpu?'gpu':'cpu';
  const cache=await caches.open('write-models-v1');
  const url=(name:string)=>new URL(name,root).href;
  const manifestURL=url('manifest.json');
  const saved=await cache.match(manifestURL);
  const response=saved || await fetch(manifestURL,{redirect:'error'});
  if(!response.ok)throw Error('manifest');
  const files:Record<string,{hash:string;size:number}>=await response.clone().json();
  if(!saved)await cache.put(manifestURL,response);
  const names=[mode+'.wasm',task.model+'.json','det.onnx',task.model+'.onnx'];
  const total=names.reduce((n,name)=>n+files[name].size,0);
  let received=0;
  async function asset(name:string){
    const {size,hash}=files[name],key=url(name);
    if(!Number.isSafeInteger(size)||size<1||size>90000000)throw Error('size');
    const saved=await cache.match(key);
    const response=saved || await fetch(key,{redirect:'error'});
    if(!response.ok || !response.body)throw Error(name);
    const reader=response.body.getReader(),bytes=new Uint8Array(size);
    let pos=0,last=0;
    while(true){
      const {value,done}=await reader.read();
      if(done)break;
      bytes.set(value,pos);pos+=value.length;
      if(pos-last>262144 || pos===size){send({id,progress:(received+pos)/total});last=pos;}
    }
    if(pos!==size || await digest(bytes)!==hash){await cache.delete(key);throw Error('integrity');}
    if(!saved)await cache.put(key,new Response(bytes));
    received+=pos;
    return bytes;
  }
  ort=await import(/* @vite-ignore */url(mode+'.js'));
  ort.env.wasm.numThreads=1;
  ort.env.wasm.wasmBinary=await asset(names[0]);
  dict=JSON.parse(new TextDecoder().decode(await asset(names[1])));
  const detector=await asset(names[2]),recognizer=await asset(names[3]);
  const create=(bytes:Uint8Array,accelerate:boolean)=>ort.InferenceSession.create(bytes,{
    executionProviders:accelerate?['webgpu','wasm']:['wasm'],graphOptimizationLevel:'all'});
  let backend='WASM';
  if(gpu){
    try{
      rec=await create(recognizer,true);
      (await run(rec,new Float32Array(3*48*320),320,48)).dispose();
      backend='WebGPU';
    }catch{
      await rec?.release().catch(()=>{});
      rec=await create(recognizer,false);
    }
  }else rec=await create(recognizer,false);
  det=await create(detector,false);
  send({id,backend,result:[]});
}
async function run(session:Session,pixels:Float32Array,w:number,h:number){
  const tensor=new ort.Tensor('float32',pixels,[1,3,h,w]);
  try{
    const output=await session.run({[session.inputNames[0]]:tensor});
    return output[session.outputNames[0]];
  }finally{tensor.dispose();}
}
function input(image:OffscreenCanvas|ImageBitmap,box:Box,w:number,h:number,detect=false){
  const width=detect?w:Math.max(w,320);
  const ctx=new OffscreenCanvas(width,h).getContext('2d',{willReadFrequently:true})!;
  ctx.fillStyle='white';ctx.fillRect(0,0,w,h);
  ctx.drawImage(image,box.x,box.y,box.right-box.x,box.bottom-box.y,0,0,w,h);
  const rgba=ctx.getImageData(0,0,w,h).data;
  const pixels=new Float32Array(width*h*3);
  for(let c=0;c<3;c++){
    const mean=detect?[.485,.456,.406][c]:.5,std=detect?[.229,.224,.225][c]:.5;
    for(let y=0;y<h;y++)for(let x=0;x<w;x++)
      pixels[(c*h+y)*width+x]=(rgba[4*(y*w+x)+2-c]/255-mean)/std;
  }
  return {pixels,width};
}
async function read(image:OffscreenCanvas|ImageBitmap,b:Box){
  const w=Math.max(1,Math.min(1280,Math.ceil(48*(b.right-b.x)/(b.bottom-b.y))));
  const {pixels,width}=input(image,b,w,48);
  const result=await run(rec,pixels,width,48);
  try{
    const classes=result.dims.at(-1)!,data=result.data as Float32Array;
    if(classes!==dict.length)throw Error('dictionary');
    // CTC blank is index 0. Preserve a few plausible alternatives for fuzzy search.
    let text='',previous=-1;
    const choices:{at:number;end:number;value:string}[]=[];
    for(let offset=0;offset<data.length;offset+=classes){
      let best=0,next=0;
      for(let i=1;i<classes;i++){
        if(data[offset+i]>data[offset+best]){next=best;best=i;}
        else if(next===best || data[offset+i]>data[offset+next])next=i;
      }
      if(best && best!==previous){
        if(next && data[offset+next]>.12 && choices.length<4)
          choices.push({at:text.length,end:text.length+dict[best].length,value:dict[next]});
        text+=dict[best];
      }
      previous=best;
    }
    return {text:text.trim(),alternatives:choices.map(c=>text.slice(0,c.at)+c.value+text.slice(c.end))};
  }finally{result.dispose();}
}
// Connected components on the detector's probability map, expanded back into page fractions.
async function scan(image:ImageBitmap,id:number){
  const k=Math.min(1,960/Math.max(image.width,image.height));
  const dim=(s:number)=>Math.max(32,Math.round(s*k/32)*32);
  const w=dim(image.width),h=dim(image.height);
  const full={x:0,y:0,right:image.width,bottom:image.height};
  const out=await run(det,input(image,full,w,h,true).pixels,w,h);
  const data=out.data as Float32Array,queue=new Int32Array(w*h),boxes:Box[]=[];
  for(let i=0;i<data.length;i++){
    if(data[i]<.3)continue;
    let x=w,y=h,right=0,bottom=0,n=1,sum=0;
    queue[0]=i;
    for(let cursor=0;cursor<n;cursor++){
      const j=queue[cursor],a=j%w,b=Math.floor(j/w);
      sum+=Math.abs(data[j]);data[j]=0;
      x=Math.min(a,x);y=Math.min(b,y);right=Math.max(right,a+1);bottom=Math.max(bottom,b+1);
      for(const p of [j-w,j+w,j-1,j+1])if(data[p]>=.3 && Math.abs(p%w-a)<=1){
        data[p]=-data[p];queue[n++]=p;
      }
    }
    if(n<10 || sum/n<.55 || bottom-y<2)continue;
    const pad=(bottom-y)*.65;
    boxes.push({x:Math.max(0,(x-pad)/w),y:Math.max(0,(y-pad)/h),right:Math.min(1,(right+pad)/w),bottom:Math.min(1,(bottom+pad)/h)});
  }
  out.dispose();
  const rows:Row[]=[];
  for(const region of boxes.slice(0,500)){
    await idle();
    send({id,heartbeat:true});
    const value=await read(image,{x:region.x*image.width,y:region.y*image.height,right:region.right*image.width,bottom:region.bottom*image.height});
    if(value.text)rows.push({kind:'page',region,...value});
  }
  return rows;
}
let pauseUntil=0;
async function idle(){
  while(pauseUntil>Date.now())await new Promise(resolve=>setTimeout(resolve,pauseUntil-Date.now()));
}
async function processTask(id:number,task:Operation){
  if(task.op==='init')return init(id,task);
  if(task.op==='scan'){
    try{send({id,result:await scan(task.image,id)});}finally{task.image.close();}
    return;
  }
  const previous=new Map(task.previous.map(r=>[r.key,r]));
  const result:Row[]=[];
  for(const line of lines(task.strokes)){
    await idle();
    send({id,heartbeat:true});
    const key=await digest(new TextEncoder().encode(JSON.stringify(line.strokes,(field,v)=>field==='afterEraser'||field==='group'?undefined:v)));
    const cached=previous.get(key);
    if(cached){result.push(cached);continue;}
    const rendered=renderLine(line);
    const value=rendered?await read(rendered.canvas,rendered.crop):{text:''};
    const s=line.strokes[0],book=s.book;
    const position=book?{id:book.id,page:book.page,region:line.box}:{id:s.id,box:line.box};
    result.push({kind:'ink',key,...position,...value});
  }
  send({id,result});
}
// Some WebGPU implementations reject readback outside session.run's own promise.
let active=0;
self.addEventListener('unhandledrejection',event=>{
  if(active && /GPUBuffer|GPUDevice|mapAsync/.test(String(event.reason))){
    event.preventDefault();
    send({id:active,error:'gpu-readback'});
  }
});
let queue=Promise.resolve();
self.onmessage=({data})=>{
  if(data.pause!==undefined){pauseUntil=data.pause;return;}
  queue=queue.then(async()=>{
    active=data.id;
    try{await processTask(data.id,data.task);}
    catch(error){send({id:data.id,error:String(error)});}
    finally{active=0;}
  });
};
