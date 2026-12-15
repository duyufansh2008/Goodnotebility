import assert from 'node:assert/strict';
import {score,cases} from '../../scripts/tutor-evaluation.mjs';
// Deliberately include incorrect replies. Passing this test checks the scorer, not model quality.
const complete=score(cases.map((c,i)=>({id:c.id,firstTextMS:100,requests:2,answer:[
  '[[row:3]] 负号遗漏。','[[row:2]] 少了交叉項。','Correct.','请核对模糊部分。','請提供題幹。',
  'Unknown.','两边同时减 3。','Lecture notes [[cite:1:187]]','位移[[cite:1:5]]和路程[[cite:1:82]]','02:13 [[cite:2:7]]'
][i]})));
assert.deepEqual(complete.failed,[]);
assert.deepEqual(complete.missing,[]);
assert.equal(complete.meanFirstTextMS,100);
assert.equal(complete.meanRequests,2);
const bad=score([{id:'long-pdf',answer:'[[cite:1:187]][[cite:1:42]]'},{id:'negative',answer:'[[row:1]]'},
                 {id:'hint',answer:'减 3，得到 7。'},{id:'blur',answer:'[[row:2]]'}]);
assert.deepEqual(bad.failed,['negative','blur','hint','long-pdf']);
assert.equal(bad.missing.length,cases.length-4);
assert.throws(()=>score([{id:'other'}]));
console.log('Synthetic case scoring and regression detection passed');
