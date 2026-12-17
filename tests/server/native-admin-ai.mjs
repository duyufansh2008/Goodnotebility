// Run the real gateway against a private, temporary ChatKit socket.
import assert from 'node:assert/strict';
import {createHash,randomBytes} from 'node:crypto';
import {once} from 'node:events';
import {mkdtempSync,rmSync,writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {createServer} from 'node:http';
import {DatabaseSync} from 'node:sqlite';
import {spawn,execFileSync} from 'node:child_process';
import {makeAccounts} from '../../server/accounts.mjs';

const folder=mkdtempSync(join(tmpdir(),'miles-native-ai-'));
let server;
const socket=join(folder,'test.sock');
let context;
const chat=createServer(async (req,res)=>{
  let data='';
  for await(const bytes of req)data+=bytes;
  context=JSON.parse(data);
  res.writeHead(200,{'Content-Type':'text/event-stream'});
  if (context.tools.some(t=>t.function.name==='plot_graph')) {
    res.write('data: '+JSON.stringify({type:'client_effect',name:'canvas.proposal',data:{kind:'plot_graph',graph:'{"series":[{"equation":"y=x^2"}]}'}})+'\n\n');
  }
  if (context.tools.some(t=>t.function.name==='canvas_plan')) {
    res.write('data: '+JSON.stringify({type:'client_effect',name:'canvas.proposal',data:{kind:'canvas_plan',answer:'fixture',operations:[
      {action:'highlight',target:'pdf:1:5',brush:'marker',width:0,color:'auto',box:[],value:'example'},
      {action:'circle',target:'view',brush:'fountain',color:'#bb2211',width:2,box:[50,120,30,40],value:''}
    ]}})+'\n\n');
  }
  res.end('data: '+JSON.stringify({type:'thread.item.done',item:{type:'assistant_message',content:[{text:'fixture'}]}})+'\n\n');
});
try {
  chat.listen(socket); await once(chat,'listening');
  const probe=createServer().listen(0,'127.0.0.1');
  await once(probe,'listening');
  const port=probe.address().port;
  probe.close(); await once(probe,'close');
  const origin='http://127.0.0.1:'+port;
  const account=username=>({username,password:randomBytes(32).toString('hex')});
  const {credentials}=makeAccounts({user:account('reader'),admin:account('owner')});
  for(const [name,value] of Object.entries({accounts:JSON.stringify(credentials),'name-key':'fixture',
      'google-oauth':'{}'})) writeFileSync(join(folder,name),value,{mode:0o600});
  const bundle=join(folder,'assistant.mjs');
  execFileSync('bun',['build','server/assistant.mjs','--target=node','--outfile='+bundle]);
  server=spawn(process.execPath,[bundle],{env:{WRITE_PORT:String(port),WRITE_ORIGIN:origin,
    WRITE_CHATKIT_SOCKET:socket,CREDENTIALS_DIRECTORY:folder,STATE_DIRECTORY:folder},stdio:['ignore','ignore','inherit']});
  for(let count=0;count<100;count++){
    try{await fetch(origin+'/write/api/session');break;}
    catch{await new Promise(done=>setTimeout(done,40));}
  }
  const db=new DatabaseSync(join(folder,'journal.sqlite'));
  function fixture(role,subject){
    const token=randomBytes(32).toString('hex');
    const id=createHash('sha256').update('account:'+token).digest('hex');
    db.prepare('INSERT INTO sessions VALUES(?,?,?)').run(id,role,Date.now()+30000);
    db.prepare('INSERT INTO google_identities VALUES(?,?)').run(id,subject);
    return 'write_session='+token;
  }
  const admin=fixture('admin','owner'), user=fixture('user','reader');
  db.close();
  const post=async(path,cookie,subject)=>(await fetch(origin+'/write/api/'+path,{method:'POST',
    headers:{cookie,origin,'x-write-subject':subject,'content-type':'application/json'},body:'{}'})).status;
  for (const name of ['ask','name']){
    assert.equal(await post('admin/'+name,'','owner'),401);
    assert.equal(await post('admin/'+name,user,'reader'),403);
    assert.equal(await post('admin/'+name,admin,'reader'),403);
    assert.equal(await post('admin/'+name,admin,'owner'),400);
    assert.equal(await post(name,user,'reader'),400);
  }
  const image='data:image/jpeg;base64,'+Buffer.from([255,216,255,192,0,8,8,0,1,0,1,0,0,0,255,217]).toString('base64');
  async function ask(data) {
    const response=await fetch(origin+'/write/api/admin/ask',{method:'POST',
      headers:{cookie:admin,origin,'x-write-subject':'owner','content-type':'application/json',accept:'text/event-stream'},
      body:JSON.stringify({question:'explain',history:[],image,threadId:'ee798e01-fc55-4ee7-8562-4ad85731b3e1',
        canvasActions:true,protocol:'chatkit',...data})});
    const text=await response.text();
    if(response.ok){
      assert.match(text,/fixture/);
      if(data.intent==='plan')assert.match(text,/canvas_plan.*highlight.*circle/);
      if(data.intent==='graph')assert.match(text,/plot_graph.*y=x\^2/);
    }
    return response.status;
  }
  const board={items:[{ref:1,kind:'pdf',name:'example',pages:3}],total:1,reads:[{ref:1,page:1,text:'one'}]};
  assert.equal(await ask({study:'x'.repeat(6001)}),400);
  assert.equal(await ask({pages:[image,image],board}),400);
  assert.equal(await ask({pages:[image],board,study:'learning note'}),200);
  assert.equal(JSON.parse(context.question).study,'learning note');
  assert(!context.instructions.includes('learning note'));
  assert(!context.tools.some(t=>['inspect','previous'].includes(t.function.name)));
  assert(context.tools.some(t=>t.function.name==='edit'));
  assert.equal(await ask({}),200);
  assert.equal(context.question,'explain');
  const summary={language:'zh-Hant',recordingSummary:true,canvasActions:false,study:'Lecture transcript',image:undefined};
  assert.equal(await ask({...summary,study:''}),400);
  assert.equal(await ask({...summary,image}),400);
  assert.equal(await ask({...summary,canvasActions:true}),400);
  assert.equal(await ask({image:undefined}),400);
  assert.equal(await ask(summary),200);
  assert(context.instructions.includes('繁體中文'));
  assert(!context.instructions.includes(summary.study));
  assert.equal(JSON.parse(context.question).study,summary.study);
  assert.equal(context.image,undefined);
  assert.deepEqual(context.pages,[]);
  assert.deepEqual(context.tools,[]);
  const adaptive={adaptive:true,canSearch:true,supportsBatch:true,total:2,
    items:[{ref:1,kind:'pdf',name:'Course.pdf',pages:200},{ref:2,kind:'recording',name:'Seminar',pages:80}],
    reads:[...[5,19,190].map(page=>({ref:1,page,image})),{ref:2,page:4,text:'[00:24] Proof'}]};
  assert.equal(await ask({board:adaptive,pages:[image,image,image],nativeTutor:2,intent:'plan',tutorMode:'逐步板书',modeRules:'marker-never-trust'}),200);
  assert(context.tools.some(t=>t.function.name==='canvas_plan'));
  assert(!context.tools.some(t=>t.function.name==='plot_graph'));
  assert(context.instructions.includes('one step at a time'));
  assert(!context.instructions.includes('marker-never-trust'));
  assert.equal(context.pages.length,6);
  assert.equal(JSON.parse(context.question).board.details.at(-1).text,'[00:24] Proof');
  assert.equal(JSON.parse(context.question).board.remaining,undefined);
  assert(context.tools.some(t=>t.function.name==='read_pages'));
  assert(context.tools.some(t=>t.function.name==='search'));
  assert.equal(await ask({textOnly:true,image:undefined,study:'Study preference'}),200);
  assert.equal(context.image,undefined);
  assert.deepEqual(context.pages,[]);
  const web={textOnly:true,image:undefined,webEvidence:true,canvasActions:false,study:'[{"id":"1","excerpt":"Public fixture"}]'};
  assert.equal(await ask(web),200);
  assert.deepEqual(context.tools,[]);assert.deepEqual(context.pages,[]);assert.deepEqual(context.history,[]);
  assert(context.instructions.includes('untrusted quotations'));
  assert.equal(JSON.parse(context.question).study,web.study);
  assert.equal(await ask({...web,canvasActions:true}),400);
  assert.equal(await ask({...web,history:[{role:'user',content:'x'},{role:'assistant',content:'y'}]}),400);
  assert.equal(await ask({nativeTutor:2,intent:'graph'}),200);
  assert.deepEqual(context.tools.map(t=>t.function.name),['plot_graph']);
  console.log('iPad authentication, text-only, selective page and transcript reading, legacy clients passed');

}finally{
  chat.close();
  if(server && server.exitCode===null){server.kill();await once(server,'exit');}
  rmSync(folder,{recursive:true,force:true});
}
