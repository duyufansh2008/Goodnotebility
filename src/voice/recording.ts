export type Cue={time:number;text:string};
export type VoiceNote={
  mime:string;duration:number;peaks:number[];marks:number[];
  ink:{id:string;time:number}[];rows:Cue[];summary?:Cue[];extract?:boolean;
};
export const voicePrefix='voice-';
export const formats=['audio/webm','audio/mp4','audio/ogg'];
export function validVoice(note:VoiceNote){
  if(!note || !formats.includes(note.mime) || !Number.isFinite(note.duration) || note.duration<=0 || note.duration>86400)return false;
  const time=(n:number)=>Number.isFinite(n) && n>=0 && n<=note.duration;
  const cues=(list:Cue[])=>Array.isArray(list) && list.length<=20000 && list.every((row,i)=>row && time(row.time) &&
    (!i || row.time>=list[i-1].time) && typeof row.text==='string' && row.text.length<=4000);
  return Array.isArray(note.peaks) && note.peaks.length>0 && note.peaks.length<=4096 &&
    note.peaks.every(v=>Number.isFinite(v) && v>=0 && v<=1) &&
    Array.isArray(note.marks) && note.marks.length<=10000 && note.marks.every(time) &&
    Array.isArray(note.ink) && note.ink.length<=100000 && note.ink.every((p,i)=>p && time(p.time) && (!i || p.time>=note.ink[i-1].time) && typeof p.id==='string' && /^[\w-]{1,96}$/.test(p.id)) &&
    cues(note.rows) && (note.summary===undefined || cues(note.summary)) && (note.extract===undefined || typeof note.extract==='boolean');
}
export function clock(seconds:number){
  const n=Math.floor(seconds);
  return Math.floor(n/60)+':'+String(n%60).padStart(2,'0');
}
export function bins(source:number[],count:number){
  const result=Array<number>(Math.min(source.length,count)).fill(0);
  for(let i=0;i<source.length;i++){
    const j=Math.floor(i*result.length/source.length);
    result[j]=Math.max(result[j],source[i]);
  }
  return result;
}
