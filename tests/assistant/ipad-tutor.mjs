import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {boardContext, tutorTools, interactivePrompt, studyInstructions} from '../../server/canvas-tools.mjs';

const bundled = JSON.parse(readFileSync(new URL('../../ios/MilesWrite/TutorTools.json',import.meta.url)));
assert.deepEqual(bundled,{tools:tutorTools,interactivePrompt,studyInstructions});
assert.equal(new Set(tutorTools.map(t=>t.function.name)).size,7);
const item = (kind,ref=1,pages=1)=>({kind,ref,name:'示例',pages,page:1,selected:false,visible:false});
const read = (ref=1,page=1)=>({ref,page,text:'资料'});
function query(items,reads,attached=0){
  return boardContext({items,total:items.length,reads},()=>true,attached);
}
function capabilities(...args){
  return query(...args).available.slice(4).map(t=>t.function.name);
}
assert.deepEqual(capabilities([item('excerpt')],[read()]),[]);
assert.deepEqual(capabilities([item('excerpt'),item('excerpt',2)],[read(),read(2)]),[]);
assert.deepEqual(capabilities([item('pdf',1,3)],[read()],1),['edit']);
assert.deepEqual(capabilities([item('pdf',1,3)],[read()]),['inspect','edit']);
assert.deepEqual(capabilities([item('image')],[read()]),['edit']);
assert.deepEqual(capabilities([item('image'),item('excerpt',2)],[read(2)]),['inspect']);
assert.deepEqual(capabilities([item('image')],[],2),[]);
assert.equal(query([item('pdf',1,3)],[read(),read(1,2)],1),undefined);
assert.equal(query([item('pdf',1,3)],[read(),read()]),undefined);
assert.equal(query([item('image')],[read(1,2)]),undefined);
assert.equal(query([item('pdf',1,3)],[read()],1).context.remaining,0);
console.log('iPad tool resource, read-only excerpts, duplicates and page budgets passed');
