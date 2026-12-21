import assert from 'node:assert/strict';
import {validColor} from '../../shared/board-text.ts';
import {validateBackup} from '../../src/ink/ink.ts';

const item = {id:'sample',tool:'text',x:0,y:0,size:12,width:80,text:'原文',color:'#aB19eF'};
const read = (version,color) => validateBackup({format:'miles-write',version,strokes:[{...item,color}]});
for (const version of [1,2,3,4]) {
  assert.deepEqual(read(version,item.color),[item]);
  for (const color of [null,undefined,0,'#123','aB19eF','#11223344','#00000g',' #112233']) {
    assert.equal(validColor(color),false);
    assert.throws(()=>read(version,color));
  }
}
