import assert from 'node:assert/strict';
import {journalLayout} from '../../shared/journal-layout.ts';
import {releaseNotes} from '../../shared/releases.ts';

const titles=releaseNotes(true).filter(s=>s.id.endsWith('-title')).slice(1,3);
const [a,b]=titles.map(t=>t.y+10);
const line=(id,y)=>({id,tool:'pencil',size:2,points:[{x:20,y},{x:60,y}]});
const ink=[line('001',a),line('002',b)];
const eraser={id:'003',tool:'eraser',size:6,points:[{x:40,y:a-16},{x:40,y:b+16}]};
const move=journalLayout([...titles,...ink,eraser]);
const [first,second]=ink.map(move);
assert.ok(first.points[0].y>second.points[0].y);
for(const stroke of [first,second]){
  assert.equal(stroke.afterEraser,eraser.id);
  const [start,end]=stroke.erasures[0].points;
  assert.ok(start.y<stroke.points[0].y && end.y>stroke.points[0].y);
}
console.log('Cross-section erasures follow both journal entries');
