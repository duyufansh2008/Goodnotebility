import {readRenderSettings} from './preferences.mjs';
export const detailedRendering = typeof location!=='undefined' && (new URLSearchParams(location.search).has('render-metrics') || typeof window!=='undefined' && readRenderSettings().recording);

export type WorkTiming={pending:number;gpuMs?:number;queueMs?:number;submitMs?:number};
type Layer='ink'|'paper-main'|'paper-worker'|'navigation'|'glass'|'glass-atlas';
const layers=new Map<Layer,{count:number;samples:number[]}>();
let refresh:{period:number;frameMs:number[];quality:number}|undefined;
let lastReport=0;

function percentiles(values:number[]){
  const sorted=values.slice().sort((a,b)=>a-b);
  const at=(p:number)=>sorted[Math.max(0,Math.ceil(p*sorted.length)-1)]??null;
  return {p50:at(.5),p95:at(.95),p99:at(.99)};
}

export function recordRenderLayer(layer:Layer,cpuMs:number){
  if(!detailedRendering)return;
  let stat=layers.get(layer);
  if(!stat)layers.set(layer,stat={count:0,samples:[]});
  stat.count++;
  stat.samples.push(cpuMs);
  if(stat.samples.length>240)stat.samples.shift();
  const now=performance.now();
  if(!lastReport)lastReport=now;
  const elapsed=now-lastReport;
  if(elapsed<1000)return;
  const period=refresh?.period,frameMs=refresh?.frameMs??[];
  let missed=0,slots=0;
  if(period)for(const dt of frameMs){
    const count=Math.max(1,Math.round(dt/period));
    slots+=count;missed+=count-1;
  }
  window.dispatchEvent(new CustomEvent('write-render-metrics',{detail:{
    cadenceMs:period??null,frameMs:percentiles(frameMs),missedCallbackRatio:slots?missed/slots:null,
    layerHz:Object.fromEntries([...layers].map(([name,{count}])=>[name,count*1000/elapsed])),
    cpuByLayer:Object.fromEntries([...layers].map(([name,{samples}])=>[name,percentiles(samples)])),
    navigationQuality:refresh?.quality??1
  }}));
  layers.clear();lastReport=now;
}

// This clock observes consecutive browser animation callbacks only while rendering is requested.
// A missed callback must not become the new refresh period during a burst of work.
export class FramePacing {
  period=1000/60;
  quality=1;
  private tick=0;
  private remaining=0;
  private interval=0;
  private previous=0;
  private intervals:number[]=[];
  private burstPeriod=Infinity;
  private pressure=0;
  private lastQuality=-Infinity;
  private lastSubmit=-Infinity;
  private frameMs:number[]=[];

  wake(){
    if(document.hidden)return;
    this.remaining=3;
    if(!this.tick)this.tick=requestAnimationFrame(this.measure);
  }
  private measure=(now:number)=>{
    const dt=now-this.previous;
    this.interval=this.previous && dt>0 ? dt : 0;
    if(this.previous && dt>0 && dt<100){
      this.intervals.push(dt);
      if(this.intervals.length>16)this.intervals.shift();
      if(this.intervals.length>=3){
        const intervals=this.intervals.slice().sort((a,b)=>a-b);
        // Use the fastest sustained cadence in this burst. Missed callbacks
        // during a pinch are load, not a reason to double the frame budget.
        this.burstPeriod=Math.min(this.burstPeriod,intervals[Math.floor(intervals.length*.2)]);
        this.period=this.burstPeriod;
      }
    }
    if(detailedRendering && this.previous && !document.hidden){
      this.frameMs.push(dt);
      if(this.frameMs.length>240)this.frameMs.shift();
    }
    this.previous=now;
    this.tick=--this.remaining ? requestAnimationFrame(this.measure) : 0;
    if(!this.tick){
      this.previous=0;
      this.intervals.length=0;
      this.burstPeriod=Infinity;
    }
  };
  early(now:number){return now-this.lastSubmit>=this.period-Math.min(1.5,this.period*.2);}
  submitted(now:number){this.lastSubmit=now;}
  feedback(now:number,cpuMs:number,timing:WorkTiming,interactive:boolean,roundTripMs=0){
    const headroom=Math.max(cpuMs,timing.gpuMs??0,(timing.queueMs??0)*.75,roundTripMs*.6)/this.period;
    const load=Math.min(2,Math.max(headroom,timing.pending>=2 ? 1.25 : 0));
    this.pressure=this.pressure*.75+load*.25;
    if(!interactive || now-this.lastQuality<220)return;
    const next=this.pressure>.9 && load>.9 ? Math.max(.625,this.quality-.125) :
      this.pressure<.37 && load<.45 && now-this.lastQuality>650 ? Math.min(1,this.quality+.125) : this.quality;
    if(next!==this.quality){this.quality=next;this.lastQuality=now;}
  }
  navigation(now:number,cpuMs:number,pending:number){
    // Compositing can miss refreshes even when the JS submission is cheap.
    // Sample the browser clock, not the time between sparse touch events.
    const budget=Math.min(1000/60,this.period);
    const missed=this.interval>budget*1.45;
    this.feedback(now,missed ? Math.max(cpuMs,this.period*1.5) : cpuMs,{pending},true);
  }
  settle(){this.pressure=0;this.quality=1;this.interval=0;}
  update(layer:Layer,cpuMs:number){
    if(!detailedRendering)return;
    refresh={period:this.period,frameMs:this.frameMs,quality:this.quality};
    recordRenderLayer(layer,cpuMs);
  }
  close(){cancelAnimationFrame(this.tick);this.tick=0;}
}
