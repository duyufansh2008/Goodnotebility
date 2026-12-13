// Local integration check. Empty POSTs stop at payload validation, before
// the assistant or a naming provider could be contacted.
import assert from 'node:assert/strict';
import {createHash,randomBytes} from 'node:crypto';
import {once} from 'node:events';
import {mkdtempSync,rmSync,writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {createServer} from 'node:net';
import {DatabaseSync} from 'node:sqlite';
import {spawn,execFileSync} from 'node:child_process';
import {makeAccounts} from '../server/accounts.mjs';

const folder=mkdtempSync(join(tmpdir(),'miles-native-ai-'));
let server;
try {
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
    CREDENTIALS_DIRECTORY:folder,STATE_DIRECTORY:folder},stdio:['ignore','ignore','inherit']});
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
  console.log('Native AI admin identity gates and existing Web routes passed');
}finally{
  if(server && server.exitCode===null){server.kill();await once(server,'exit');}
  rmSync(folder,{recursive:true,force:true});
}
