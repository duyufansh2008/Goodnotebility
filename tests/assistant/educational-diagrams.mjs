import assert from 'node:assert/strict';
import {mkdtemp,rm} from 'node:fs/promises';
import {createServer} from 'node:http';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {once} from 'node:events';
import {finalizeProposal,tools,tutorTools} from '../../server/canvas-tools.mjs';
import {streamChatKit} from '../../server/chatkit-proxy.mjs';
import {frame} from '../fixtures/chatkit-events.mjs';

const proposal=diagram=>({kind:'diagram',place:true,title:'Lesson diagram',diagram});
const chart=proposal({layout:'line',values:[2,4,1,8],xLabel:'Time',yLabel:'Distance'});
const shapes=['circle','triangle','rectangle'];
const flow=proposal({layout:'flow',steps:['Observe','Measure','Compare']});
assert.equal(finalizeProposal(chart).diagram.lines.length,3);
for(const shape of shapes)assert.equal(finalizeProposal(proposal({layout:'geometry',shape,label:'Shape'})).diagram.lines.length,1);
assert.equal(finalizeProposal(flow).diagram.labels.length,3);
assert.deepEqual(finalizeProposal({kind:'sheet',place:true,title:'Values',rows:[[1,2]]}).rows,[[1,2]]);

const arbitrary=proposal({lines:[{color:'#ff0000',points:[[1,2],[3,4]]}],labels:[]});
for(const input of [
  arbitrary,
  proposal({...chart.diagram,svg:'<svg/>'}),
  proposal({...chart.diagram,image:'data:image/png;base64,AAAA'}),
  proposal({...chart.diagram,values:[5,Infinity]}),
  proposal({layout:'geometry',shape:'portrait',label:'Photo'}),
  {kind:'image',title:'Photo',place:true,image:'https://example.com/photo.png'},
])assert.throws(()=>finalizeProposal(input));

const folder=await mkdtemp(join(tmpdir(),'write-diagram-'));
const socket=join(folder,'model.sock');
const previousSocket=process.env.WRITE_CHATKIT_SOCKET;
const upstream=createServer(async(req,res)=>{
  for await(const chunk of req)void chunk;
  res.writeHead(200,{'Content-Type':'text/event-stream'});
  res.end(frame('proposal',output)+frame('done'));
});
let output=chart;
const frontend=createServer((req,res)=>{
  const url=new URL(req.url,'http://localhost');
  const protocol=url.searchParams.get('protocol') || 'chatkit';
  const context={tools:url.searchParams.has('no-tools')?[]:url.searchParams.has('materials')?tutorTools:tools,toolResults:{diagram:'Educational diagram'},streamError:'Output rejected'};
  void streamChatKit(context,res,AbortSignal.timeout(5000),protocol)
    .catch(()=>{if(!res.writableEnded)res.end(frame('failure','Output rejected'));});
});
try{
  upstream.listen(socket);await once(upstream,'listening');
  process.env.WRITE_CHATKIT_SOCKET=socket;
  frontend.listen(0,'127.0.0.1');await once(frontend,'listening');
  const base='http://127.0.0.1:'+frontend.address().port;
  const ask=async path=>(await fetch(base+path)).text();
  const accepted=await ask('/');
  assert.match(accepted,/"lines":\[/);
  assert.doesNotMatch(accepted,/"layout":"line"/);
  assert.match(await ask('/?protocol=legacy'),/event: proposal/);
  assert.doesNotMatch(await ask('/?no-tools'),/canvas\.proposal/);
  for(const command of [{kind:'read_pages',ref:1,pages:[5,17,83]},{kind:'search',ref:1,query:'derivative'}]){
    output=command;
    const result=await ask('/?materials');
    assert(result.includes(JSON.stringify(command)));
    assert.match(await ask('/'),/Output rejected/);
  }
  output={kind:'read_pages',ref:1,pages:[5,5,16,3,16]};
  assert.match(await ask('/?materials'),/"pages":\[5,16,3\]/);
  for(const pages of [[0],[1,1.2],[],[true],['5']]){
    output={kind:'read_pages',ref:1,pages};
    assert.match(await ask('/?materials'),/Output rejected/);
  }
  output=arbitrary;
  for(const path of ['/','/?protocol=legacy']){
    const rejected=await ask(path);
    assert.match(rejected,/Output rejected/);
    assert.doesNotMatch(rejected,/#ff0000|canvas\.proposal|event: proposal/);
  }
  console.log('Canvas output enforces fixed educational templates in both streaming protocols');
}finally{
  if(previousSocket===undefined)delete process.env.WRITE_CHATKIT_SOCKET;
  else process.env.WRITE_CHATKIT_SOCKET=previousSocket;
  await Promise.all([frontend,upstream].map(server=>new Promise(resolve=>server.close(resolve))));
  await rm(folder,{recursive:true,force:true});
}
