import assert from 'node:assert/strict';
import { inkPoints, validateBackup } from '../../src/ink.ts';

const points=[[0,0],[1,0.2],[2,0],[3,-0.1],[4,0]].map(([x,y],i)=>({
  x,y,t:i*8,p:0.2+i/10,alt:1,az:0.4,roll:0.1
}));
const stroke={id:'slow',tool:'pencil',size:2,angle:0,points,stabilizeZoom:1};
const visible=[...inkPoints(stroke)];
assert.ok(visible[1].y>0 && visible[1].y<points[1].y);
assert.deepEqual(visible[1],{...points[1],y:visible[1].y});
assert.equal(visible[0],points[0]);
assert.equal(visible.at(-1),points.at(-1));
for(let length=1;length<=points.length;length++) {
  const prefix=[...inkPoints({...stroke,points:points.slice(0,length)})];
  assert.deepEqual(prefix.slice(0,-1),visible.slice(0,length-1));
  assert.equal(prefix.at(-1),points[length-1]);
}
for(const raw of [
  {...stroke,stabilizeZoom:undefined},
  {...stroke,points:points.map(p=>({...p,t:p.t/8}))},
  {...stroke,points:[points[0],{...points[1],y:0},{...points[2],x:1,y:1}]}
]) assert.deepEqual([...inkPoints(raw)],raw.points);
const backup={format:'miles-write',version:1,strokes:[stroke]};
assert.deepEqual([...inkPoints(validateBackup(JSON.parse(JSON.stringify(backup)))[0])],visible);
assert.throws(()=>validateBackup({...backup,strokes:[{...stroke,stabilizeZoom:0}]}));

// Simulate browser-provided opportunities above 120 Hz and an overloaded GPU.
const {FramePacing}=await import('../../src/render/pacing.ts');
const callbacks=new Map();
let nextFrame=0;
globalThis.document={hidden:false};
globalThis.requestAnimationFrame=cb=>{callbacks.set(++nextFrame,cb);return nextFrame;};
globalThis.cancelAnimationFrame=id=>callbacks.delete(id);
const pacing=new FramePacing();
for(let i=1;i<=24;i++){
  pacing.wake();
  const frame=[...callbacks.values()];
  callbacks.clear();
  frame.forEach(cb=>cb(i*1000/144));
}
assert(Math.abs(pacing.period-1000/144)<.01);
pacing.submitted(200);
assert(pacing.early(207),'input can use the next browser opportunity above 120 Hz');
for(let i=0;i<18;i++)pacing.feedback(1000+i*30,2,{pending:2,queueMs:24,gpuMs:13},true);
assert(pacing.quality<1);
const lowered=pacing.quality;
pacing.feedback(1540,0,{pending:0,gpuMs:.2},true);
assert.equal(pacing.quality,lowered,'one fast frame does not switch the raster scale');
pacing.settle();
assert.equal(pacing.quality,1);
pacing.settle();
for(let i=1;i<=12;i++){
  pacing.wake();
  const frame=[...callbacks.values()];
  callbacks.clear();
  frame.forEach(cb=>cb(2000+i*33));
  pacing.navigation(2000+i*33,.3,0);
}
assert(pacing.quality<1,'slow callbacks reduce navigation work even when submission is cheap');
pacing.settle();
assert.equal(pacing.quality,1);
pacing.close();
assert.equal(callbacks.size,0);

// A ProMotion burst followed by sustained missed callbacks must keep the
// original 8.33 ms budget. A later burst can run on a different display.
const promotion=new FramePacing();
let stamp=100;
function advance(hz,count,wake=true){
  for(let i=0;i<count;i++){
    if(wake)promotion.wake();
    stamp+=1000/hz;
    const pending=[...callbacks.values()];
    callbacks.clear();
    for(const callback of pending)callback(stamp);
    if(wake)promotion.navigation(stamp,.2,0);
  }
}
advance(120,12);
advance(60,32);
assert(Math.abs(promotion.period-1000/120)<.01);
assert(promotion.quality<1);
advance(60,3,false);
promotion.settle();
advance(60,12);
assert(Math.abs(promotion.period-1000/60)<.01);
promotion.close();
assert.equal(callbacks.size,0);

// A lens touching the atlas edge should not trigger a texture upload each frame.
const {lensTexture}=await import('../../src/render/lens-texture.ts');
let uploads=0;
const origin={x:0,y:0,zoom:1};
const atlas={origin,width:1024,height:768,canvas:{width:1024,height:768},paint:()=>{}};
const sample=lensTexture(()=>uploads++);
for(let i=0;i<6;i++)sample(atlas,{...origin,x:-i},-2,-2,90,180);
assert.equal(uploads,1);
sample(atlas,{...origin,x:350},0,0,90,180);
assert.equal(uploads,2);

const {bins,percentile}=await import('../../src/render/report-shape.mjs');
const legacy=Array(21).fill(0);legacy[16]=1;
assert.equal(percentile(legacy,'frameFps',.5).value,120);
for(const n of [24,59,61,110,111,119,120,121]){
  const counts=Array(bins.frameFps.length+1).fill(0);
  counts[n]=1;
  assert.equal(percentile(counts,'frameFps',.5).value,n);
}
