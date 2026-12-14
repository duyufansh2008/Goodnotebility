import assert from 'node:assert/strict';
import {randomUUID} from 'node:crypto';
import {once} from 'node:events';
import {createServer} from 'node:http';
import {DatabaseSync} from 'node:sqlite';
import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import test from 'node:test';
import {makeAccounts} from '../../server/accounts.mjs';
import {openDiagnostics} from '../../server/ios-diagnostics.mjs';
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

test('v2 accepts bounded timing and delayed incidents without private fields',async t=>{
  const db=new DatabaseSync(':memory:');
  const sink=openDiagnostics(db);
  t.after(()=>{sink.close();db.close()});
  const totals={count:72000,totalMicros:600000000,peakMicros:251000,over50ms:3};
  const current={build:135,metal:430,updatedFrames:72001,frames:totals,callbacks:totals,inputs:totals};
  const summary={count:1200,p95:8333,p99:16667};
  const samples={current,previous:{...current,build:129},preferredHz:120,frames:summary,callbacks:summary,
    inputs:summary,writing:summary,pan:summary,zoom:summary,hover:summary};
  const report={schema:2,device:'iPad',version:'1.6.3',system:'18.5.0',build:135,thermal:1,memoryMB:310,
    lowPower:false,metal:true,refreshHz:120,zoom:250,events:['launch','writing','zoom'],frameMicros:Array(60).fill(8333),
    samples,incidents:[{period:1700000000,hangs:2,longestHangMS:840,cpu:1,disk:0}],
    exits:{period:1700000000,version:'129',mixedVersions:true,abnormal:0,badAccess:1,watchdog:1,memoryLimit:1,
      backgroundWatchdog:0,backgroundMemoryLimit:1,backgroundPressure:0},
    crashes:Array.from({length:16},(_,occurrence)=>({occurrence,period:1700000000,version:'129',
      signal:6,exception:10,binary:randomUUID(),offsets:Array(24).fill(0xffffffff)}))};
  const send=value=>sink.submit({method:'POST',headers:{'x-real-ip':'local','content-length':String(Buffer.byteLength(JSON.stringify(value)))}},async()=>value);
  const {id}=await send(report);
  assert.deepEqual(JSON.parse(db.prepare('SELECT report FROM ios_diagnostics WHERE id=?').get(id).report),report);
  for(const patch of [{samples:{...samples,notes:'private'}},{samples:{...samples,inputs:{...summary,count:1201}}},
    {incidents:[{...report.incidents[0],url:'private'}]},{crashes:[{...report.crashes[0],version:'private'}]},
    {crashes:[...report.crashes,report.crashes[0]]},{exits:{...report.exits,rawStack:'private'}},{schema:1,crashes:[]}]){
    await assert.rejects(send({...report,...patch}),{status:422});
  }
  await assert.rejects(send({...report,pad:'x'.repeat(16384)}),{status:413});
  assert.equal(db.prepare('SELECT COUNT(*) AS n FROM ios_diagnostics').get().n,1);
});
