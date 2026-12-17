import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {boardContext, tutorTools, interactivePrompt, studyInstructions} from '../../server/canvas-tools.mjs';

import {localizedTutorTools, tutorPrompt} from '../../server/tutor-prompts.mjs';
import catalog from '../../shared/tutor-prompts.json' with {type:'json'};

// Ignoring human-facing descriptions, the model must see byte-equivalent protocols in every language.
function withoutDescriptions(value){
  return JSON.stringify(value,(key,v)=>key==='description'?undefined:v);
}
for(const [key, entries] of Object.entries(catalog)){
  assert.deepEqual(Object.keys(entries).sort(),['en','zh-Hans','zh-Hant'],key);
  for(const language of Object.keys(entries))assert(tutorPrompt(key,language).trim(),key);
}
for(const language of ['en','zh-Hans','zh-Hant']){
  const localized=localizedTutorTools(tutorTools,language);
  assert.equal(withoutDescriptions(localized),withoutDescriptions(tutorTools));
  for(const {function:f} of localized){
    assert.equal(f.description,tutorPrompt('tool.'+f.name,language));
    if(f.parameters.properties.place)
      assert.equal(f.parameters.properties.place.description,tutorPrompt('tool.place',language));
  }
  for(const key of ['customRead','customTutor','hostBoard'])assert(tutorPrompt(key,language).includes('[[cite:'));
  assert(tutorPrompt('study',language).includes('[[row:3]]'));
  assert(tutorPrompt('publicEvidence',language).includes('[1]'));
  assert(tutorPrompt('appleSearch',language).includes('lookupPublicSources'));
}
assert(tutorPrompt('language','zh-Hant').includes('繁體中文'));
assert(tutorPrompt('language','zh-Hans').includes('简体中文'));
assert.throws(()=>tutorPrompt('language','invented'));
const bundled = JSON.parse(readFileSync(new URL('../../ios/MilesWrite/TutorTools.json',import.meta.url)));
assert.deepEqual(bundled,{tools:tutorTools,interactivePrompt,studyInstructions});
assert.equal(new Set(tutorTools.map(t=>t.function.name)).size,8);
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

// New clients advertise batch reads. All titles are visible before any page is read.
const directory=[item('pdf',1,200),item('recording',2,120),item('audio_locked',3),
  ...Array.from({length:147},(_,i)=>item('image',i+4))];
const adaptive=(reads,extras={})=>boardContext({items:directory,total:directory.length,reads,
  adaptive:true,canSearch:true,supportsBatch:true,...extras},()=>true,3);
assert.equal(adaptive([]).context.catalog.length,150);
assert.equal(adaptive([]).context.details.length,0);
assert.equal(adaptive([]).pages.length,0);
assert.equal(adaptive([]).context.remaining,undefined);
const related=[read(1,5),read(1,190),read(1,2),read(2,51)];
const answer=adaptive(related,{searchContext:'ref=1 page=190'});
assert.deepEqual(answer.context.details.map(({ref,page})=>[ref,page]),[[1,5],[1,190],[1,2],[2,51]]);
assert.deepEqual(answer.available.slice(4).map(t=>t.function.name),['inspect','edit','search','read_pages']);
assert(!adaptive([read(2,51)]).available.some(t=>t.function.name==='edit'));
assert(!adaptive([],{supportsBatch:false}).available.some(t=>t.function.name==='read_pages'));
assert.equal(adaptive([read(3)]),undefined);
assert.equal(adaptive([read(1,201)]),undefined);
assert.equal(adaptive([...related,read(1,190)]),undefined);
console.log('Tutor resource, 150 titles, multi-page reads, transcript cues and legacy clients passed');
