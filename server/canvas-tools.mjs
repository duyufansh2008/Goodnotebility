import {tutorPrompt} from './tutor-prompts.mjs';
import {validBoardTool,catalogSize,readLimit} from '../shared/assistant-board-tools.ts';
import {validProposal} from '../shared/assistant-artifacts.ts';
import {educationalDiagram} from './educational-diagram.mjs';

const number={type:'number'},string={type:'string'};
const array=items=>({type:'array',items});
const object=properties=>({type:'object',properties,required:Object.keys(properties),additionalProperties:false});
const place={type:'boolean',description:tutorPrompt('tool.place', 'zh-Hans')};
const tool=(name,description,properties)=>({type:'function',function:{name,description,parameters:object({place,...properties})}});
const literal=value=>({type:'string',enum:[value]});
export const tools=[
  tool('previous',tutorPrompt('tool.previous', 'zh-Hans'),{}),
  tool('text',tutorPrompt('tool.text', 'zh-Hans'),{text:string}),
  tool('diagram',tutorPrompt('tool.diagram', 'zh-Hans'),{title:string,diagram:{anyOf:[
    object({layout:literal('line'),values:array(number),xLabel:string,yLabel:string}),
    object({layout:literal('geometry'),shape:{type:'string',enum:['triangle','rectangle','circle']},label:string}),
    object({layout:literal('flow'),steps:array(string)}),
  ]}}),
  tool('sheet',tutorPrompt('tool.sheet', 'zh-Hans'),{title:string,rows:array(array({anyOf:[string,number]}))})
];
export function finalizeProposal(data){
  if(!data || typeof data!=='object')throw Error('生成内容格式错误');
  // Models sometimes repeat a page within one comparison. Normalize before
  // validation so every client reads it once, preserving requested order.
  if(data.kind==='read_pages' && Array.isArray(data.pages))
    data={kind:data.kind,ref:data.ref,pages:[...new Set(data.pages)]};
  if(validBoardTool(data))return data;
  const {kind,place,title}=data;
  let proposal;
  switch(kind){
    case 'diagram': proposal={kind,place,title,diagram:educationalDiagram(data.diagram)};break;
    case 'sheet': proposal={kind,place,title,rows:data.rows};break;
    case 'text': proposal={kind,place,text:data.text};break;
    case 'previous': proposal={kind,place};break;
    default: throw Error('生成内容格式错误');
  }
  if(!validProposal(proposal))throw Error('生成内容格式错误');
  return proposal;
}

const integer={type:'integer'};
const boardTool=(name,description,properties)=>({type:'function',function:{name,description,parameters:object(properties)}});
const inspect=boardTool('inspect',tutorPrompt('tool.inspect', 'zh-Hans'),{ref:integer,page:integer});
const edit=boardTool('edit',tutorPrompt('tool.edit', 'zh-Hans'),{ref:integer,change:{anyOf:[
  object({action:literal('rewrite'),text:string}),
  object({action:literal('rename'),name:string}),
  object({action:literal('cells'),cells:array(object({row:integer,column:integer,value:{anyOf:[string,number]}}))}),
  object({action:literal('transform'),scale:number,degrees:number})
]}});

const batch=boardTool('read_pages',tutorPrompt('tool.read_pages', 'zh-Hans'),{ref:integer,pages:array(integer)});
const search=boardTool('search',tutorPrompt('tool.search', 'zh-Hans'),{ref:integer,query:{type:'string',minLength:1,maxLength:96}});

// This contract is bundled for direct providers as well.
export const tutorTools=[...tools,inspect,edit,search,batch];

export function boardContext(input,readImage,attachments=0){
  const {items,total,reads,canSearch,searchContext}=input;
  const adaptive = input.adaptive===true;
  const seen = new Set(), counts = new Map();
  if(canSearch!==undefined && typeof canSearch!=='boolean' ||
      searchContext!==undefined && (typeof searchContext!=='string' || searchContext.length>900))return;
  if(!Array.isArray(items) || !items.length || items.length>catalogSize || !Number.isSafeInteger(total) ||
     items.length>total || total>100000 ||
     !Number.isInteger(attachments) || attachments<0 || !Array.isArray(reads) || (!adaptive && reads.length+attachments>readLimit)) return;
  const catalog=[];
  for(const entry of items){
    if(!entry || entry.ref!==catalog.length+1 || typeof entry.kind!=='string' || entry.kind.length>20 ||
       typeof entry.name!=='string' || entry.name.length>255 ||
       ![entry.page,entry.pages].every(n=>n===undefined || Number.isInteger(n) && n>=1 && n<=100000))return;
    const {ref,kind,name,page,pages}=entry;
    catalog.push({ref,kind,name,page,pages,visible:entry.visible===true,selected:entry.selected===true});
  }
  const pages=[],details=[];
  for(const read of reads){
    if(!read || !validBoardTool({kind:'inspect',ref:read.ref,page:read.page}) || read.ref>items.length || catalog[read.ref-1].kind==='audio_locked' ||
       read.page>(items[read.ref-1].pages ?? 100000) ||
       seen.has(read.ref+'-'+read.page) ||
       (read.text!==undefined && (typeof read.text!=='string' || read.text.length>32000)) ||
       (read.image!==undefined && !readImage(read.image)) || (!read.text && !read.image))return;
    seen.add(read.ref+'-'+read.page);
    counts.set(read.ref,(counts.get(read.ref) ?? 0)+1);
    details.push({ref:read.ref,page:read.page,text:read.text,image:read.image?pages.push(read.image):undefined});
  }
  const available=[...tools];
  const real=catalog.filter(entry=>!['excerpt','audio_locked'].includes(entry.kind));
  const remaining=adaptive?undefined:readLimit-attachments-reads.length;
  const readable=entry=>(counts.get(entry.ref) ?? 0)<(entry.pages ?? 100000);
  if((adaptive || remaining) && real.some(readable))
    available.push(inspect);
  if(real.some(entry=>entry.kind!=='recording' && counts.has(entry.ref)))available.push(edit);
  const documents=real.filter(e=>['pdf','word','presentation','epub','recording'].includes(e.kind) && readable(e));
  if(canSearch && (adaptive || remaining) && documents.length)available.push(search);
  if(adaptive && input.supportsBatch===true && documents.length)available.push(batch);
  const inlineReferences=input.inlineReferences===true || undefined;
  return {available,pages,context:{total,catalog,details,remaining,searchContext,inlineReferences}};
}
// Compatibility exports for the checked-in iOS tool contract.
export const boardInstructions = tutorPrompt('hostBoard', 'zh-Hans');
export const interactivePrompt = tutorPrompt('interactive', 'zh-Hans');
export const studyInstructions = tutorPrompt('study', 'zh-Hans');
