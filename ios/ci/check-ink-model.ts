// Development-only fixture generator. Never imported by, or packaged into, the app.
// bun ios/ci/check-ink-model.ts [--update]
import { readFileSync, writeFileSync } from 'node:fs';
import { inkPoints, nib, predictedTip, support, type Point, type Stroke } from '../../src/ink/ink.ts';
import { adjustShape, fitShape, type Shape } from '../../src/ink/shapes.ts';
import { inkKnot } from '../../src/ink/ai-gesture.ts';

type Trace = {
  label: string, tool?: Stroke['tool'], size?: number, angle?: number, zoom?: number, ms?: number,
  points: number[][], future?: number[][]
};
const traces: Trace[] = [
  { label: 'light pressure and tilt', points: [[0,1,0,0,0,0.7,1], [1,1.35,12,0.23,0.1,0.9,1.4], [2,1,23,1,1.55,0,0.1]] },
  { label: 'marker broad edge', tool: 'marker', angle: 1.4, size: 23,
    points: [[0,0,0,.32,1.4,1.6,2.3], [2,.1,16,.87,.65,2.3,3.8], [4,0,39,.5,1.35,1,1]] },
  { label: 'round eraser', tool: 'eraser', size: 31, points: [[0,0,0,.1,.2,.3,.4]] },
  { label: 'slow cross-axis jitter', points: [[0,0,2], [1.5,.42,11], [3.2,.1,20], [4.7,-.28,31], [6,0,40]] },
  { label: 'steeper zoom protects detail', zoom: 6, points: [[0,0,0], [1,.21,8], [2,0,16]] },
  { label: 'no smoothing after pause', points: [[0,0,0], [1,.1,90], [2,0,96]] },
  { label: '120Hz pressure stays real', ms: 1000/120, points: [[1,2,0], [5,2,4], [9,2,8,.67,1.1,2,3]],
    future: [[11,2,10,1,.12,0,0], [14,2,13], [26,2,25]] },
  { label: 'straight distance clipped', zoom: 2, points: [[1,1,0], [31,1,3]], future: [[71,1,11]] },
  { label: 'oblique short lookahead', points: [[0,0,0], [4,0,4], [8,3,9]], future: [[20,12,24]] },
  { label: 'corner cancels future', points: [[0,0,0], [5,0,5], [5,6,11]], future: [[5,20,18]] },
  { label: 'extrapolation rejects reversal', points: [[0,1,0], [9,2,8]], future: [[9,2,8], [1,1,10]] },
  { label: 'stationary ignores forecast', points: [[0,0,0], [.12,0,5]], future: [[2,0,12]] }
];
const asSample = ([x,y,t,p=.5,alt=Math.PI/2,az=0,roll=0]: number[]):Point => ({x,y,t,p,alt,az,roll});
const sample = (p:Point) => [p.x,p.y,p.t,p.p,p.alt,p.az,p.roll];
const output = traces.map(({label, tool='pencil', size=2.5, angle=0, zoom=1, ms=1000/60, points, future=[]})=>{
  const raw = points.map(asSample);
  const stroke:Stroke = {id:'trace',tool,size,angle,points:raw,stabilizeZoom:tool==='pencil'?zoom:undefined};
  return {label,tool,size,angle,zoom,ms,points,future, ink:[...inkPoints(stroke)].map(sample),
    prediction:predictedTip(raw,future.map(asSample),ms,zoom).map(sample),
    contacts:raw.map(p=>{
      const n=nib(p,stroke), offset=support(n,-.6,.8);
      return [n.a,n.b,n.angle,offset.x,offset.y];
    })};
});
function xy(r:number,w:number=1,h:number=1){return [w*Math.cos(r),h*Math.sin(r)]}
function polygon(w:number,h:number,angle:number) {
  const c=Math.cos(angle),s=Math.sin(angle);
  return [[0,0],[w,0],[w,h],[0,h],[0,0]].map(([x,y])=>[1+x*c-y*s,5+x*s+y*c]);
}
const outlines = [
  [[0,0],[1,.05],[15,.4],[90,.2]], polygon(64,64,.35), polygon(100,56,.66),
  Array.from({length:17},(_,i)=>xy(i*Math.PI/8,18,18)), [[0,0],[2,3]], [[0,2],[5,16],[88,0],[14,20]]
];
const encode = (shape: Shape | undefined) => shape && {kind:shape.kind,values:[shape.x,shape.y,shape.rx,shape.ry,shape.angle]};
const shapes = outlines.map(outline=>{
  const points=outline.map(([x,y],i)=>asSample([x,y,i*6]));
  const s=fitShape(points,1);
  const knot=inkKnot({id:'s',points,tool:'pencil',size:2.5,angle:0},1);
  return {outline,shape:encode(s),adjusted:encode(s && adjustShape(s,points.at(-1)!,{x:20,y:-45})),
    knot:knot && [knot.x,knot.y,knot.radius]};
});

const path=new URL('../MilesWriteTests/InkModelTests.swift',import.meta.url);
const source=readFileSync(path,'utf8');
const compact=(value: unknown)=>JSON.stringify(value,(_,v)=>typeof v==='number' ? Number(v.toPrecision(13)) : v);
const generated=['{"traces":[',output.map(compact).join(',\n'),'],"shapes":[',shapes.map(compact).join(',\n'),']}'].join('\n');
const marker=/(private let webInkVectors = #"""\n)[\s\S]*?(\n"""#)/;
if(!marker.test(source))throw Error('Missing fixture marker');
const withFixtures=source.replace(marker,(_,start,end)=>start+generated+end);
if(process.argv.includes('--update'))writeFileSync(path,withFixtures);
else if(source!==withFixtures)throw Error('Web ink formulas changed. Review with --update and rerun InkModelTests.');
console.log('Web ink reference: '+output.length+' traces, '+shapes.length+' shapes; generated directly from web sources.');
