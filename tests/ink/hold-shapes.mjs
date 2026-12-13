import assert from 'node:assert/strict';
import { fitShape, adjustShape, validShape, shapeBox } from '../../src/ink/shapes.ts';
import { validateBackup } from '../../src/ink/ink.ts';

const path=(vertices)=>vertices.flatMap(([x,y],i)=>{
  if(!i)return [{x,y}];
  const [px,py]=vertices[i-1];
  return Array.from({length:12},(_,j)=>({x:px+(x-px)*(j+1)/12,y:py+(y-py)*(j+1)/12}));
});
const circle=Array.from({length:81},(_,i)=>{
  const a=2*Math.PI*i/80, r=40+Math.sin(5*a)*1.4;
  return {x:100+r*Math.cos(a),y:120+r*Math.sin(a)};
});
const through=path([[2,10],[56,12],[103,9]]);
for(const [kind,points] of [
  ['circle',circle],['line',through],
  ['square',path([[0,0],[35,36],[0,72],[-36,36],[0,0]])],
  ['rectangle',path([[12,2],[84,26],[72,62],[0,38],[12,2]])]
]){
  const shape=fitShape(points,1);assert.equal(shape?.kind,kind);
  assert.ok(validShape(shape));assert.ok(shapeBox(shape,2).right>shape.x);
  assert.ok(validShape(adjustShape(shape,points.at(-1),{x:130,y:30})));
  const stroke={id:'fitted',tool:'pencil',size:3,angle:0,shape,points:points.map(p=>({...p,alt:1,az:0,roll:0,t:1,p:.5}))};
  const file={version:1,format:'miles-write',strokes:[stroke]};
  assert.deepEqual(validateBackup(JSON.parse(JSON.stringify(file)))[0],stroke);
  assert.throws(()=>validateBackup({...file,strokes:[{...stroke,shape:{...shape,rx:-4}}]}));
}
for(const points of [path([[0,0],[7,2]]),path([[0,0],[40,60],[70,-22],[100,25]]),path([[0,0],[45,65],[81,0],[0,0]]),[...circle,...circle]])assert.equal(fitShape(points,1),undefined);
