import {test} from 'node:test';
import assert from 'node:assert/strict';
import {Readable} from 'node:stream';
import {EventEmitter} from 'node:events';
import {publicLink,createResearchRoute} from '../../server/tutor-web.mjs';

const query={query:'entropy',language:'en'};
const article={pageid:42,index:1,title:'Entropy',extract:'A state function.'};
const json=value=>Response.json(value);
function fixture({signed=false,key,enabled=true,fetcher=async()=>json({query:{pages:[article]}})}={}){
  const sent=[];
  const route=createResearchRoute({origin:'https://app.example',session:()=>signed?{subject:'mock'}:undefined,
    enabled:()=>enabled,paidKey:()=>key,request:async(url,opts)=>{sent.push([new URL(url),opts]);return fetcher(url,opts);}});
  async function call(body=query,other={}){
    const req=Readable.from([Buffer.from(JSON.stringify(body))]);req.method='POST';
    req.headers={origin:'https://app.example','content-type':'application/json',authorization:'ignored',cookie:'ignored',...other};
    req.socket={remoteAddress:'test'};
    const res=new EventEmitter();res.setHeader=()=>{};res.end=v=>{res.data=JSON.parse(v);};
    await route(req,res);return res.data;
  }
  return {call,sent};
}
test('no key: keyword and language select one fixed public encyclopedia, with article text and stable citation',async()=>{
  const {call,sent}=fixture({signed:true});
  assert.deepEqual(await call(),{scope:'wikipedia',sources:[{title:'Entropy',excerpt:'A state function.',url:'https://en.wikipedia.org/?curid=42'}]});
  const [[url,options]]=sent;assert.equal(url.origin,'https://en.wikipedia.org');
  assert.equal(url.searchParams.get('gsrsearch'),'entropy');assert.equal(url.searchParams.get('prop'),'extracts');
  assert.equal(options.redirect,'error');assert.deepEqual(Object.keys(options.headers).sort(),['Accept','User-Agent']);
});
test('guest never consumes a paid credential; Traditional Chinese uses zh extracts',async()=>{
  const f=fixture({key:'synthetic'});
  await f.call({query:'能量',language:'zh-Hant'});
  assert.equal(f.sent[0][0].origin,'https://zh.wikipedia.org');assert.equal(f.sent[0][0].searchParams.get('variant'),'zh-hant');
  assert.equal(f.sent[0][1].headers.Authorization,undefined);
});
test('authorized general search gets only explicit text; no URL from a result is fetched',async()=>{
  const f=fixture({signed:true,key:'synthetic',fetcher:async()=>json({results:[
    {url:'https://public.edu/article',title:'Public title',content:'Public passage.'},
    {url:'http://private.test/a',title:'skip',content:'skip'},
    {url:'https://public.edu/article#part',title:'duplicate',content:'same'},
    {url:'https://public.edu/result',title:'empty'}
  ]})});
  assert.deepEqual(await f.call(),{scope:'web',sources:[{url:'https://public.edu/article',title:'Public title',excerpt:'Public passage.'}]});
  const [[url,opts]]=f.sent;assert.equal(f.sent.length,1);assert.equal(url.href,'https://api.tavily.com/search');
  assert.deepEqual(JSON.parse(opts.body),{query:'entropy',max_results:3,search_depth:'basic',include_answer:false,include_raw_content:false});
  assert.equal(opts.redirect,'error');assert.equal(opts.headers.Authorization,'Bearer synthetic');assert.equal(opts.headers.cookie,undefined);
});
test('queries with unexpected context, length, origin or type make zero provider requests',async()=>{
  const f=fixture();
  for(const input of [{...query,history:[]},{...query,attachments:[]},{...query,query:''},{...query,query:'x'.repeat(241)},{...query,language:'other'}]){
    await assert.rejects(f.call(input),e=>e.status===400);
  }
  await assert.rejects(f.call(query,{origin:'https://other.test'}),e=>e.status===403);
  await assert.rejects(f.call(query,{'content-type':'text/plain'}),e=>e.status===415);
  assert.equal(f.sent.length,0);
});
test('bounded traffic and bounded unsanitized upstream input',async()=>{
  const f=fixture();
  for(let i=0;i<4;i++)await f.call();
  await assert.rejects(f.call(),e=>e.status===429);assert.equal(f.sent.length,4);
  const huge=fixture({fetcher:async()=>new Response('x'.repeat(100000),{headers:{'content-type':'application/json'}})});
  await assert.rejects(huge.call(),e=>e.status===503);
});
test('no sources vs unavailable: never synthesize a fake success or retry through a different provider',async()=>{
  const empty=fixture({fetcher:async()=>json({batchcomplete:true})});
  assert.deepEqual(await empty.call(),{scope:'wikipedia',sources:[]});
  for(const fetcher of [async()=>json({error:{code:'busy'}}),async()=>Response.redirect('https://other.test'),async()=>{throw Error('timeout');}]){
    const f=fixture({fetcher});await assert.rejects(f.call(),e=>e.status===503);assert.equal(f.sent.length,1);
  }
});
test('only clickable public HTTPS article candidates survive',()=>{
  for(const url of ['file:///a','http://public.edu/a','https://private.local/a','https://device.internal/a','https://user@public.edu/a','https://public.edu:444/a','https://127.0.0.1/a','https://[::1]/a'])
    assert.equal(publicLink(url),null);
  assert.equal(publicLink('https://public.edu/topic#part'),'https://public.edu/topic');
});

test('operator disable makes zero calls for both guest and paid accounts',async()=>{
  for(const signed of [false,true]){
    const f=fixture({signed,key:'synthetic',enabled:false});
    await assert.rejects(f.call(),e=>e.status===503);assert.equal(f.sent.length,0);
  }
});
