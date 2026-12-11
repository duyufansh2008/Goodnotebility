import assert from 'node:assert/strict';
import { inkPoints, validateBackup } from '../src/ink.ts';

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
