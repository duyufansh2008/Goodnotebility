import assert from 'node:assert/strict';
import {randomUUID} from 'node:crypto';
import {once} from 'node:events';
import {createServer} from 'node:http';
import {DatabaseSync} from 'node:sqlite';
import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import test from 'node:test';
import {makeAccounts} from '../../server/accounts.mjs';
import {openAccess} from '../../server/access.mjs';

test('iOS diagnostics accepts a limited anonymous report and never serves it',async t=>{
  const dir=mkdtempSync(tmpdir()+'/ios-report-');
  const filename=dir+'/db';
  const server=createServer((req,res)=>access.route(req,res).catch(error=>{
    res.statusCode=error.status || 500;res.end();
  }));
  server.listen(0,'127.0.0.1');
  await once(server,'listening');
  const origin='http://127.0.0.1:'+server.address().port;
  const {credentials}=makeAccounts({user:{username:'user',password:randomUUID()},admin:{username:'admin',password:randomUUID()}});
  const access=openAccess({filename,origin,credentials});
  const db=new DatabaseSync(filename);
  t.after(()=>{db.close();access.close();server.close();rmSync(dir,{recursive:true});});
  const url=origin+'/write/api/ios/diagnostics';
  const send=(data,from=origin,type='application/json')=>fetch(url,{method:'POST',body:JSON.stringify(data),headers:{origin:from,'content-type':type}});
  const crash={signal:6,exception:10,binary:randomUUID(),offsets:[16,32]};
  const report={schema:1,device:'iPad',version:'1.5.1',system:'18.5.0',build:100,thermal:1,memoryMB:310,
    lowPower:false,metal:true,refreshHz:120,zoom:250,events:['launch','writing','zoom'],frameMicros:[8000],crashes:[crash]};
  assert.equal((await fetch(url)).status,405);
  assert.equal((await send(report,'https://example.org')).status,403);
  assert.equal((await send(report,origin,'text/plain')).status,415);
  for(const invalid of [{notes:'secret'},{events:['notebook']},{version:'a'},{crashes:[{...crash,text:'secret'}]},{zoom:999}]){
    assert.equal((await send({...report,...invalid})).status,422);
  }
  assert.equal((await send('x'.repeat(8192))).status,413);
  const res=await send(report);
  assert.equal(res.status,201);
  const {id}=await res.json();
  assert.match(id,/^[0-9a-f-]{36}$/);
  const rows=db.prepare('SELECT * FROM ios_diagnostics').all();
  assert.equal(rows.length,1);
  assert.equal(rows[0].id,id);
  assert.deepEqual(JSON.parse(rows[0].report),report);
  assert.equal((await send({...report,crashes:[]})).status,201);
  assert.equal((await send(report)).status,201);
  assert.equal((await send(report)).status,201);
  assert.equal((await send(report)).status,201);
  assert.equal((await send(report)).status,429);
});
