import {createOnlineRecognizer,initASRModule,type OnlineRecognizer,type OnlineStream} from '@sherpaw/asr';
import {model,weights} from './model';
import type {Cue} from './recording';

const send=(message:unknown)=>self.postMessage(message);
let decoder:OnlineRecognizer,stream:OnlineStream;
let offset=0,duration=0,previous='';
const rows:Cue[]=[];
async function prepare(){
  const module=await initASRModule();
  const cache=await caches.open(model);
  const total=weights.reduce((n,f)=>n+f[1],0);
  let completed=0;
  for(const [file,size,hash] of weights){
    const url=new URL(import.meta.env.BASE_URL+model+'/'+file,location.origin);
    const stored=await cache.match(url);
    const response=stored ?? await fetch(url,{cache:'no-store',redirect:'error'});
    if(!response.ok || !response.body)throw Error();
    const reader=response.body.getReader(),data=new Uint8Array(size);
    let filled=0,reported=-1;
    for(;;){
      const {value,done}=await reader.read();
      if(done)break;
      data.set(value,filled);filled+=value.byteLength;
      const progress=Math.floor((completed+filled)*100/total);
      if(progress!==reported){send({progress});reported=progress;}
    }
    const digest=new Uint8Array(await crypto.subtle.digest('SHA-256',data));
    if(filled!==size || Array.from(digest,v=>v.toString(16).padStart(2,'0')).join('')!==hash){
      await cache.delete(url);throw Error();
    }
    if(!stored)await cache.put(url,new Response(data));
    module.FS_createDataFile('/',file.replace('.int8',''),data,true,false,true);
    completed+=size;
  }
  decoder=createOnlineRecognizer(module,{modelConfig:{debug:0},rule3MinUtteranceLength:12});
  stream=decoder.createStream();
  send({ready:true});
}
function feed(samples:Float32Array,rate:number,final=false){
  stream.acceptWaveform(rate,samples);
  if(final)stream.inputFinished();
  else duration+=samples.length/rate;
  while(decoder.isReady(stream))decoder.decode(stream);
  const result=decoder.getResult(stream),text=String(result.text || '').trim();
  if(text && text!==previous){send({caption:text});previous=text;}
  if(final || decoder.isEndpoint(stream)){
    const time=Math.min(duration,offset+Math.max(0,Number(result.timestamps?.[0]) || 0));
    if(text)rows.push({time,text:text.slice(0,4000)});
    offset=duration;previous='';
    if(!final)decoder.reset(stream);
  }
  if(final){stream.free();decoder.free();send({rows});}
  else send({processed:duration,seconds:samples.length/rate});
}
self.onmessage=({data})=>{
  if(data.init)void prepare().catch(()=>send({error:true}));
  else if(data.end)feed(new Float32Array(Math.floor(data.rate*.8)),data.rate,true);
  else feed(data.samples,data.rate);
};
