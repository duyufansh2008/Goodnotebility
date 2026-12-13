import samplerURL from './sampler.js?url&no-inline';
import {bins,clock,formats,type VoiceNote} from './recording';
import {localFileLimit} from '../documents/documents';

export class Capture {
  private source?:MediaStream;
  private recorder?:MediaRecorder;
  private context?:AudioContext;
  private ticker?:number;
  private sampler?:AudioWorkletNode;
  private began=0;
  private elapsed=0;
  private closed=false;
  private stopped?:Promise<void>;
  private parts:Blob[]=[];
  private peaks:number[]=[];
  readonly marks:number[]=[];
  readonly ink:VoiceNote['ink']=[];
  get time(){return this.elapsed+(this.began?(performance.now()-this.began)/1000:0);}
  get paused(){return this.recorder?.state==='paused';}
  async begin(meter:(seconds:number,peaks:number[])=>void,stop:()=>void,live?:(data:Float32Array,rate:number)=>void){
    const mimeType=formats.find(m=>MediaRecorder.isTypeSupported(m));
    if(!mimeType)throw Error();
    const source=await navigator.mediaDevices.getUserMedia({audio:{channelCount:1},video:false});
    this.source=source;
    if(this.closed){this.close();throw Error();}
    const recorder=this.recorder=new MediaRecorder(source,{mimeType,audioBitsPerSecond:48000});
    const ctx=this.context=new AudioContext();
    await ctx.resume();
    const input=ctx.createMediaStreamSource(source),analyser=ctx.createAnalyser();
    input.connect(analyser);
    if(live){
      await ctx.audioWorklet.addModule(samplerURL);
      const sampler=this.sampler=new AudioWorkletNode(ctx,'voice-sampler');
      sampler.port.onmessage=e=>{if(e.data && !this.paused)live(e.data,ctx.sampleRate);};
      input.connect(sampler).connect(ctx.destination);
    }
    if(this.closed)throw Error();
    let bytes=0;
    recorder.ondataavailable=({data})=>{
      if(data.size){bytes+=data.size;this.parts.push(data);}
      if(bytes>=localFileLimit-1024*1024)stop();
    };
    recorder.onerror=stop;
    this.stopped=new Promise<void>(resolve=>{recorder.onstop=()=>{resolve();stop();};});
    source.getAudioTracks()[0].onended=stop;
    const samples=new Float32Array(analyser.fftSize);
    recorder.start(1000);
    this.began=performance.now();
    this.ticker=window.setInterval(()=>{
      if(this.paused)return;
      analyser.getFloatTimeDomainData(samples);
      let high=0;
      for(const value of samples)high=Math.max(high,Math.abs(value));
      this.peaks.push(Math.min(1,Math.sqrt(high)));
      meter(this.time,this.peaks.slice(-64));
      if(this.time>=86390)stop();
    },100);
  }
  pause(){
    if(this.paused){this.recorder?.resume();this.began=performance.now();}
    else{this.recorder?.pause();this.elapsed=this.time;this.began=0;}
  }
  async finish(){
    const recorder=this.recorder!;
    const duration=Math.max(.01,this.time);
    clearInterval(this.ticker);
    if(recorder.state!=='inactive')recorder.stop();
    this.source?.getTracks().forEach(t=>t.stop());
    const sampler=this.sampler;
    if(sampler)await new Promise<void>(resolve=>{
      const timer=setTimeout(resolve,300);
      sampler.port.addEventListener('message',e=>{if(!e.data){clearTimeout(timer);resolve();}});
      sampler.port.postMessage('flush');
    });
    await this.stopped;
    this.close();
    const mime=(this.parts[0]?.type || recorder.mimeType).split(';')[0];
    const blob=new Blob(this.parts,{type:mime});
    const voice:VoiceNote={mime,duration,marks:this.marks,ink:this.ink,rows:[],peaks:this.peaks.length?bins(this.peaks,1024):[0]};
    return {voice,blob};
  }
  close(){
    this.closed=true;
    clearInterval(this.ticker);
    this.source?.getTracks().forEach(t=>t.stop());
    this.sampler?.disconnect();
    if(this.context?.state!=='closed')void this.context?.close().catch(()=>{});
  }
}

export function thumbnail(note:VoiceNote){
  const canvas=document.createElement('canvas');canvas.width=680;canvas.height=140;
  const ctx=canvas.getContext('2d')!;
  ctx.scale(2,2);
  ctx.fillStyle='#f2f7fc';ctx.fillRect(0,0,340,70);
  ctx.fillStyle='#1260bb';ctx.beginPath();ctx.arc(34,35,19,0,Math.PI*2);ctx.fill();
  ctx.fillStyle='#fff';ctx.beginPath();ctx.moveTo(30,27);ctx.lineTo(42,35);ctx.lineTo(30,43);ctx.fill();
  ctx.fillStyle='#246cb9';
  const bars=bins(note.peaks,52);
  bars.forEach((h,i)=>{const half=1+Math.round(18*h);ctx.fillRect(67+4*i,35-half,2,half*2);});
  ctx.fillStyle='#173d67';ctx.font='600 13px system-ui';ctx.textAlign='right';ctx.fillText(clock(note.duration),326,40);
  return canvas.toDataURL('image/png');
}
