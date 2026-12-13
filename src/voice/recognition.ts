import {language} from '../locales/i18n';
import type {Cue} from './recording';
import {model,weights} from './model';

export async function installed(){
  if(!await caches.has(model))return false;
  const cache=await caches.open(model);
  const urls=await cache.keys();
  return weights.every(([file])=>urls.some(req=>req.url.endsWith('/'+model+'/'+file)));
}
export const removeModel=()=>caches.delete(model);

export class Recognition {
  private worker=new Worker(new URL('./voice-asr.ts',import.meta.url),{type:'module'});
  private pending?:{resolve:(rows:Cue[])=>void;reject:()=>void};
  private rate=16000;
  private stopped=false;
  private buffered=0;
  private notify?:(duration:number)=>void;

  async start(show:(message:string)=>void){
    await new Promise<Cue[]>((resolve,reject)=>{
      this.pending={resolve,reject};
      this.worker.onerror=()=>this.cancel();
      this.worker.onmessage=({data})=>{
        if(data.error){this.cancel();return;}
        if(data.ready)resolve([]);
        if(data.progress!==undefined)show('X-ASR · '+data.progress+'%');
        if(data.caption)show(data.caption);
        if(data.processed!==undefined){
          this.buffered=Math.max(0,this.buffered-data.seconds);
          this.notify?.(data.processed);
        }
        if(data.rows)this.pending?.resolve(data.rows);
      };
      this.worker.postMessage({init:true});
    });
    this.pending=undefined;
  }
  feed(samples:Float32Array,rate:number){
    if(this.stopped)return;
    // Preserve the audio recording if transcription cannot keep up.
    this.buffered+=samples.length/rate;
    if(this.buffered>30){this.cancel();return;}
    this.rate=rate;
    this.worker.postMessage({samples,rate},[samples.buffer]);
  }
  async fromFile(blob:Blob,show:(progress:number)=>void){
    // Decode at 16 kHz and use the microphone channel. Keep only one batch in flight.
    const context=new OfflineAudioContext(1,1,16000);
    const audio=await context.decodeAudioData(await blob.arrayBuffer());
    const data=audio.getChannelData(0);
    for(let offset=0;offset<data.length;offset+=8000){
      if(this.stopped)throw Error();
      await new Promise<Cue[]>((resolve,reject)=>{
        this.pending={resolve,reject};
        this.notify=duration=>{show(Math.min(100,Math.floor(duration/audio.duration*100)));resolve([]);};
        this.feed(data.slice(offset,offset+8000),audio.sampleRate);
      });
    }
    this.notify=undefined;
    return this.finish();
  }
  async finish(){
    if(this.stopped)throw Error();
    try{
      return await new Promise<Cue[]>((resolve,reject)=>{
        this.pending={resolve,reject};
        this.worker.postMessage({end:true,rate:this.rate});
      });
    }finally{this.cancel();}
  }
  cancel(){
    this.stopped=true;this.worker.terminate();this.pending?.reject();this.pending=undefined;
  }
}

type LocalSummarizer={summarize:(s:string)=>Promise<string>;destroy:()=>void};
type BrowserModels={Summarizer?:{availability:(options:object)=>Promise<string>;create:(options:object)=>Promise<LocalSummarizer>}};
export async function summarize(rows:Cue[]){
  const api=(globalThis as BrowserModels).Summarizer;
  const locale=language==='en'?'en':'zh';
  const options={type:'key-points',format:'plain-text',length:'short',expectedInputLanguages:[locale],outputLanguage:locale};
  let session:LocalSummarizer|undefined;
  const sections:Cue[][]=[];
  for(const row of rows){
    const last=sections.at(-1);
    if(!last || row.time-last[0].time>=120 || last.length>=22)sections.push([row]);
    else last.push(row);
  }
  try{
    // Use an already available on-device model. Never invoke an online summarizer.
    if(api && await api.availability(options)==='available'){
      session=await api.create(options);
      const summary:Cue[]=[];
      for(const section of sections){
        const text=(await session.summarize(section.map(r=>r.text).join('\n'))).trim();
        if(!text)throw Error();
        summary.push({text:text.slice(0,4000),time:section[0].time});
      }
      return {summary,extract:false};
    }
  }catch{/* Fall back to verbatim passages, distinctly labeled in the card. */}
  finally{session?.destroy();}
  const score=(row:Cue)=>Math.min(row.text.length,100)+(/重点|注意|结论|因此|记住|important|remember|therefore/i.test(row.text)?60:0);
  return {summary:sections.map(section=>section.reduce((a,b)=>score(a)>=score(b)?a:b)),extract:true};
}
