import assert from 'node:assert/strict';
import {randomBytes,createHash,randomUUID} from 'node:crypto';
import {once} from 'node:events';
import {mkdtempSync,rmSync} from 'node:fs';
import {createServer} from 'node:http';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {DatabaseSync} from 'node:sqlite';
import test from 'node:test';
import {makeAccounts} from '../../server/accounts.mjs';
import {openAccess} from '../../server/access.mjs';

test('native login binds the browser, one-use ticket, state, verifier and web session separately',async t=>{
  const server=createServer((req,res)=>access.route(req,res).catch(error=>{
    res.statusCode=error.status || 500;res.end();
  }));
  server.listen(0,'127.0.0.1');
  await once(server,'listening');
  const origin='http://127.0.0.1:'+server.address().port;
  const {credentials}=makeAccounts({user:{username:'user',password:randomUUID()},admin:{username:'admin',password:randomUUID()}});
  const access=openAccess({filename:':memory:',origin,credentials,
    google:{client_id:'ios-fixture',client_secret:randomUUID(),redirect_uris:[origin+'/write/api/auth/google/callback']},
    googleRequest:async (url,init)=>url.endsWith('/userinfo')
      ?Response.json({sub:'fixture',email:'fixture@example.test',email_verified:true})
      :Response.json({access_token:randomUUID(),refresh_token:init.body.get('code')==='notes'?'note-grant':randomUUID(),scope:'openid https://www.googleapis.com/auth/'+
        (init.body.get('code')==='notes' || init.body.get('refresh_token')==='note-grant'?'drive.readonly':'drive.appdata'),expires_in:3600})
  });
  t.after(()=>{access.close();server.close();});
  const native=origin+'/write/api/auth/google/ios';
  const secret=()=>randomBytes(32).toString('base64url');
  const verifier=secret(),state=secret();
  const challenge=createHash('sha256').update(verifier).digest('base64url');
  const start=()=>fetch(native+'?'+new URLSearchParams({state,challenge}),{redirect:'manual'});
  const post=(url,body,cookie='',source=origin)=>fetch(url,{method:'POST',redirect:'manual',
    headers:{Origin:source,...(cookie && {'X-Write-Subject':'fixture'}),'Content-Type':'application/json',Cookie:cookie},body:JSON.stringify(body)});
  const cookie=response=>response.headers.get('set-cookie').split(';')[0];
  function callback(location,token,code='fixture'){
    const uri=new URL(location);
    assert.equal(uri.origin,'https://accounts.google.com');
    const url=new URL(uri.searchParams.get('redirect_uri'));
    url.searchParams.set('state',uri.searchParams.get('state'));url.searchParams.set('code',code);
    return fetch(url,{redirect:'manual',headers:{Cookie:token}});
  }
  assert.equal((await fetch(native)).status,400);
  const browser=await start();
  assert.equal(browser.status,303);
  const location=browser.headers.get('location');
  const rejected=await callback(location,'');
  assert.equal(rejected.headers.get('location').startsWith('/write/'),true);
  const result=await callback(location,cookie(browser));
  assert.equal(result.status,303);
  assert.equal(result.headers.get('set-cookie').includes('write_session='),false);
  const handoff=new URL(result.headers.get('location'));
  assert.equal(handoff.protocol,'mileswrite:');
  assert.equal(handoff.host,'oauth');
  assert.equal(handoff.pathname,'/complete');
  assert.equal(handoff.searchParams.get('state'),state);
  const params={code:handoff.searchParams.get('code'),state,verifier};
  assert.equal((await post(native,params,'','https://example.test')).status,403);
  assert.equal((await post(native,{...params,verifier:secret()})).status,403);
  assert.equal((await post(native,{...params,state:secret()})).status,403);
  const session=await post(native,params);
  assert.equal(session.status,200);
  const info=await session.json();
  assert.equal(info.subject,'fixture');
  assert.equal(info.drive,true);
  assert.equal((await post(native,params)).status,403);
  assert.equal((await post(origin+'/write/api/drive-token',{},cookie(session))).status,200);
  const linked=async()=>{
    const flow=await fetch(native+'?'+new URLSearchParams({state,challenge,mode:'notability'}),{redirect:'manual'});
    const consent=flow.headers.get('location');
    assert.equal(new URL(consent).searchParams.get('scope'),'openid https://www.googleapis.com/auth/drive.readonly');
    const result=await callback(consent,cookie(flow),'notes');
    const code=new URL(result.headers.get('location')).searchParams.get('code');
    assert.ok(code);
    return {code,state,verifier};
  };
  const notes=origin+'/write/api/notability-token';
  assert.deepEqual(await (await post(notes,{},cookie(session))).json(),{authorize:true});
  assert.equal((await post(native,await linked())).status,403);
  const link=await linked();
  const linkedSession=await post(native,link,cookie(session));
  assert.equal((await linkedSession.json()).notability,true);
  assert.equal(linkedSession.headers.has('set-cookie'),false);
  assert.equal((await post(native,link,cookie(session))).status,403);
  assert.equal((await (await post(notes,{},cookie(session))).json()).subject,'fixture');
  const unlink=await fetch(notes,{method:'DELETE',headers:{Origin:origin,Cookie:cookie(session),'X-Write-Subject':'fixture'}});
  assert.equal(unlink.status,200);
  assert.deepEqual(await (await post(notes,{},cookie(session))).json(),{authorize:true});
  assert.equal((await post(origin+'/write/api/drive-token',{},cookie(session))).status,200);
  const mismatch=await fetch(origin+'/write/api/drive-token',{method:'POST',
    headers:{Origin:origin,Cookie:cookie(session),'X-Write-Subject':'another-user'}});
  assert.equal(mismatch.status,403);
  const expires=await start();
  const issued=await callback(expires.headers.get('location'),cookie(expires));
  const staleCode=new URL(issued.headers.get('location')).searchParams.get('code');
  const now=Date.now();
  const clock=t.mock.method(Date,'now',()=>now+61000);
  try{assert.equal((await post(native,{...params,code:staleCode})).status,403);}
  finally{clock.mock.restore();}
  const cancel=await start();
  const target=new URL(cancel.headers.get('location'));
  const deny=new URL(target.searchParams.get('redirect_uri'));
  deny.searchParams.set('state',target.searchParams.get('state'));
  deny.searchParams.set('error','access_denied');
  const denied=await fetch(deny,{redirect:'manual',headers:{Cookie:cookie(cancel)}});
  const error=new URL(denied.headers.get('location'));
  assert.equal(error.searchParams.get('error'),'cancelled');
  assert.equal(error.searchParams.has('code'),false);
  const replay=await callback(location,cookie(browser));
  assert.equal(replay.headers.get('location').startsWith('/write/'),true);
  const web=await post(origin+'/write/api/auth/google/start',{mode:'login'});
  const regular=await callback((await web.json()).url,cookie(web));
  assert.equal(regular.headers.get('location').startsWith('/write/'),true);
  assert.equal(regular.headers.get('set-cookie').includes('write_session='),true);
});

async function deletionFixture(t){
  const server=createServer((req,res)=>access.route(req,res).catch(error=>{
    res.statusCode=error.status || 500;res.end();
  }));
  server.listen(0,'127.0.0.1');
  await once(server,'listening');
  const origin='http://127.0.0.1:'+server.address().port;
  const {credentials}=makeAccounts({user:{username:'user',password:randomUUID()},admin:{username:'admin',password:randomUUID()}});
  const upstream=[],revocations=[],hooks={};
  const folder=mkdtempSync(join(tmpdir(),'google-delete-')),filename=join(folder,'fixture.sqlite');
  const config={filename,origin,credentials,
    google:{client_id:'ios-fixture',client_secret:randomUUID(),redirect_uris:[origin+'/write/api/auth/google/callback']},
    googleRequest:async (url,init)=>{
      upstream.push(url);
      if(url==='https://oauth2.googleapis.com/revoke'){
        revocations.push({url,method:init.method,redirect:init.redirect,form:[...init.body],signal:init.signal,
          type:init.headers['Content-Type']});
        return hooks.revoke?hooks.revoke(init.signal):new Response(null);
      }
      if(url.endsWith('/userinfo'))return Response.json({sub:init.headers.Authorization.split(':')[1],email_verified:false});
      if(init.body.get('grant_type')==='refresh_token'){
        const [kind,user]=init.body.get('refresh_token').split(':');
        await hooks.refresh?.(kind,user);
        return Response.json({access_token:user,scope:'https://www.googleapis.com/auth/'+kind,expires_in:3600});
      }
      const [kind,user]=init.body.get('code').split(':');
      await hooks.exchange?.(kind,user);
      if(kind==='delete')return Response.json({access_token:'proof:'+user,scope:'openid',expires_in:3600});
      return Response.json({access_token:'login:'+user,refresh_token:kind+':'+user,scope:'openid https://www.googleapis.com/auth/'+kind,expires_in:3600});
    }
  };
  let access=openAccess(config);
  function restart(){access.close();access=openAccess(config);}
  const db=new DatabaseSync(filename);
  t.after(()=>{server.close();access.close();db.close();rmSync(folder,{recursive:true,force:true});});
  const native=origin+'/write/api/auth/google/ios',deletion=origin+'/write/api/account/delete';
  const session=origin+'/write/api/session',drive=origin+'/write/api/drive-token';
  const post=(url,body,cookie='',subject='alpha',source=origin)=>fetch(url,{method:'POST',redirect:'manual',
    headers:{Origin:source,...(subject && {'X-Write-Subject':subject}),'Content-Type':'application/json',Cookie:cookie},body:JSON.stringify(body)});
  const cookie=response=>response.headers.get('set-cookie').split(';')[0];
  async function begin(mode){
    const verifier=randomBytes(32).toString('base64url'),state=randomBytes(32).toString('base64url');
    const challenge=createHash('sha256').update(verifier).digest('base64url');
    const start=await fetch(native+'?'+new URLSearchParams({mode,state,challenge}),{redirect:'manual'});
    assert.equal(start.status,303);
    const provider=new URL(start.headers.get('location'));
    if(mode==='delete'){
      assert.equal(provider.searchParams.get('scope'),'openid');
      assert.equal(provider.searchParams.get('access_type'),'online');
    }
    const callback=new URL(provider.searchParams.get('redirect_uri'));
    callback.searchParams.set('state',provider.searchParams.get('state'));
    return {callback,browser:cookie(start),state,verifier};
  }
  async function ticket(mode,user='alpha',rejected=false,page){
    const {callback,browser,state,verifier}=page ?? await begin(mode);
    callback.searchParams.set('code',(mode==='delete'?'delete':mode==='notability'?'drive.readonly':'drive.appdata')+':'+user);
    const auth=await fetch(callback,{redirect:'manual',headers:{Cookie:browser}});
    assert.equal(auth.status,303);
    assert.equal(auth.headers.get('set-cookie').includes('write_session='),false);
    const handoff=new URL(auth.headers.get('location'));
    const code=handoff.searchParams.get('code');
    if(rejected){
      assert.equal(code,null);
      assert.equal(handoff.searchParams.get('error'),'failed');
      return;
    }
    assert.ok(code);
    assert.deepEqual([...handoff.searchParams.keys()],['code','state']);
    return {code,state,verifier};
  }
  async function webLogin(){
    const start=await post(origin+'/write/api/auth/google/start',{mode:'login'});
    const provider=new URL((await start.json()).url);
    const callback=new URL(provider.searchParams.get('redirect_uri'));
    callback.searchParams.set('state',provider.searchParams.get('state'));
    return user=>{
      callback.searchParams.set('code','drive.appdata:'+user);
      return fetch(callback,{redirect:'manual',headers:{Cookie:cookie(start)}});
    };
  }
  const proof=async(subject='alpha')=>({...await ticket('delete',subject),subject});
  return {db,upstream,revocations,hooks,native,deletion,session,drive,post,cookie,ticket,proof,begin,webLogin,restart,
    notes:origin+'/write/api/notability-token'};
}

test('account deletion requires fresh same-subject Google proof; never deletes Drive files',async t=>{
  const {db,upstream,revocations,native,deletion,session,drive,notes,post,cookie,ticket}=await deletionFixture(t);
  const alpha=cookie(await post(native,await ticket('login','alpha')));
  const secondAlpha=cookie(await post(native,await ticket('login','alpha')));
  const beta=cookie(await post(native,await ticket('login','beta')));
  assert.equal((await post(native,await ticket('notability','alpha'),alpha)).status,200);
  assert.equal((await post(notes,{},alpha)).status,200);
  const ordinary=await ticket('login','alpha');
  assert.equal((await post(deletion,{...ordinary,subject:'alpha'},alpha)).status,403);
  const proof=await ticket('delete','alpha');
  const stored=db.prepare("SELECT grant FROM ios_google_tickets WHERE role='delete'").get();
  assert.ok(stored.grant && !stored.grant.includes('proof:alpha'));
  assert.equal((await post(native,proof)).status,403);
  assert.equal((await post(deletion,{...proof,subject:'beta'},beta,'beta')).status,403);
  assert.equal((await post(deletion,{...proof,subject:'alpha'},beta,'alpha')).status,403);
  assert.equal((await post(deletion,{...proof,subject:'alpha'},alpha,'beta')).status,403);
  assert.equal((await post(deletion,{...proof,subject:'alpha',verifier:'x'.repeat(43)},alpha)).status,403);
  assert.equal((await post(deletion,{...proof,subject:'alpha'},alpha,'alpha','https://example.test')).status,403);
  assert.equal((await post(drive,{},alpha)).status,200);
  assert.equal(revocations.length,0);
  const result=await post(deletion,{...proof,subject:'alpha'},'',null); // SDK-only login, no site cookie
  assert.equal(result.headers.has('set-cookie'),false);
  assert.deepEqual(await result.json(),{deleted:true,googleRevoked:true});
  assert.equal((await post(deletion,{...proof,subject:'alpha'})).status,403);
  assert.equal((await post(native,ordinary)).status,403); // outstanding tickets from other sessions invalidated
  assert.deepEqual(await (await fetch(session,{headers:{Cookie:alpha}})).json(),{role:null});
  assert.deepEqual(await (await fetch(session,{headers:{Cookie:secondAlpha}})).json(),{role:null});
  assert.equal((await post(drive,{},alpha)).status,401);
  assert.equal((await post(drive,{},beta,'beta')).status,200);
  assert.equal(db.prepare('SELECT 1 FROM drive_grants WHERE subject=?').get('alpha'),undefined);
  assert.equal(db.prepare('SELECT 1 FROM notability_grants WHERE subject=?').get('alpha'),undefined);
  assert.equal(db.prepare('SELECT 1 FROM ios_google_tickets WHERE subject=?').get('alpha'),undefined);
  assert.equal(revocations.length,1);
  const [{signal,...sent}]=revocations;
  assert.ok(signal instanceof AbortSignal);
  assert.deepEqual(sent,{url:'https://oauth2.googleapis.com/revoke',method:'POST',redirect:'error',
    type:'application/x-www-form-urlencoded',form:[['token','proof:alpha']]});
  assert.ok(upstream.every(url=>['https://oauth2.googleapis.com/token','https://oauth2.googleapis.com/revoke',
    'https://openidconnect.googleapis.com/v1/userinfo'].includes(url)));
});

test('only the fresh openid token is retried, at most once inside the deletion request',async t=>{
  const {db,revocations,hooks,native,deletion,post,cookie,ticket,proof,drive}=await deletionFixture(t);
  for(const [responses,expected] of [
    [['timeout',200],true],[[429,200],true],[[503,503],false],[[400],false],[[302],false],[[202],false],[[429],false]
  ]){
    const login=cookie(await post(native,await ticket('login')));
    const confirmation=await proof();
    const start=revocations.length,seen=[];
    hooks.revoke=()=>{
      seen.push(db.prepare('SELECT count(*) AS n FROM google_identities').get().n);
      const status=responses[seen.length-1];
      if(status==='timeout')throw new DOMException('fixture','TimeoutError');
      return new Response('upstream details must stay private',{status,
        headers:status===429?{'Retry-After':responses.length===1?'120':'0'}:{}});
    };
    const result=await post(deletion,confirmation,login);
    assert.equal(result.status,200);
    assert.deepEqual(await result.json(),{deleted:true,googleRevoked:expected});
    assert.deepEqual(seen,responses.map(()=>0));
    assert.equal(revocations.length,start+responses.length);
    for(const sent of revocations.slice(start))assert.deepEqual(sent.form,[['token','proof:alpha']]);
    assert.equal((await post(drive,{},login)).status,401);
    assert.equal((await post(deletion,confirmation)).status,403);
  }
});

test('transaction rollback, expiry, legacy proof and mismatched ciphertext cannot trigger revocation',async t=>{
  const {db,revocations,native,deletion,post,cookie,ticket,proof,drive}=await deletionFixture(t);
  const login=cookie(await post(native,await ticket('login')));
  const expired=await proof();
  db.exec("UPDATE ios_google_tickets SET expires=0 WHERE role='delete'");
  assert.equal((await post(deletion,expired,login)).status,403);
  const legacy=await proof();
  assert.equal(db.prepare("SELECT count(*) AS n FROM ios_google_tickets WHERE role='delete'").get().n,1);
  db.exec("CREATE TRIGGER abort_delete BEFORE DELETE ON sessions BEGIN SELECT RAISE(ABORT,'fixture'); END");
  assert.equal((await post(deletion,legacy,login)).status,500);
  assert.equal((await post(drive,{},login)).status,200);
  assert.equal(revocations.length,0);
  db.exec("DROP TRIGGER abort_delete; UPDATE ios_google_tickets SET grant='' WHERE role='delete'");
  assert.deepEqual(await (await post(deletion,legacy,login)).json(),{deleted:true,googleRevoked:false});
  assert.equal((await post(drive,{},login)).status,401);
  const first=await proof(),other=await proof('beta');
  db.exec("UPDATE ios_google_tickets SET grant=(SELECT grant FROM ios_google_tickets WHERE subject='beta') WHERE subject='alpha'");
  assert.deepEqual(await (await post(deletion,first)).json(),{deleted:true,googleRevoked:false});
  assert.equal(revocations.length,0);
  assert.deepEqual(await (await post(deletion,other,'','beta')).json(),{deleted:true,googleRevoked:true});
  assert.deepEqual(revocations.map(row=>row.form),[[['token','proof:beta']]]);
});

test('a newer authorization invalidates old delete proofs and stops an outstanding retry',{timeout:15000},async t=>{
  const {revocations,hooks,native,deletion,post,cookie,ticket,proof,drive,notes,session}=await deletionFixture(t);
  const stale=await proof();
  const exchanging=Promise.withResolvers(),finish=Promise.withResolvers();
  hooks.exchange=kind=>{if(kind==='delete'){exchanging.resolve();return finish.promise;}};
  const oldCallback=ticket('delete','alpha',true);
  await exchanging.promise;
  const previous=cookie(await post(native,await ticket('login')));
  finish.resolve();
  await oldCallback;
  delete hooks.exchange;
  assert.equal((await post(deletion,stale,previous)).status,403);
  assert.equal(revocations.length,0);
  const entered=Promise.withResolvers(),release=Promise.withResolvers();
  hooks.revoke=signal=>{entered.resolve(signal);return release.promise;};
  const confirmation=await proof();
  const pending=post(deletion,confirmation,previous);
  const signal=await entered.promise;
  let current;
  try{
    assert.equal((await post(deletion,confirmation)).status,403);
    assert.equal((await post(drive,{},previous)).status,401);
    const beta=cookie(await post(native,await ticket('login','beta')));
    assert.equal((await post(drive,{},beta,'beta')).status,200);
    assert.equal(signal.aborted,false);
    current=cookie(await post(native,await ticket('login')));
    assert.equal(signal.aborted,true);
  }finally{release.resolve(new Response(null,{status:503}));}
  assert.deepEqual(await (await pending).json(),{deleted:true,googleRevoked:false});
  assert.equal((await post(drive,{},current)).status,200);
  assert.equal((await post(native,await ticket('notability'),current)).status,200);
  for(const url of [notes,drive,session]){
    const result=await fetch(url,{method:'DELETE',headers:{Origin:new URL(url).origin,Cookie:current,'X-Write-Subject':'alpha'}});
    assert.equal(result.status,200);
  }
  assert.equal(revocations.length,1);
});

test('pending authorization and token refresh cannot return access after deletion',{timeout:15000},async t=>{
  const {hooks,native,deletion,post,cookie,ticket,proof,drive,notes,db}=await deletionFixture(t);
  const login=cookie(await post(native,await ticket('login')));
  assert.equal((await post(native,await ticket('notability'),login)).status,200);
  const confirmation=await proof();
  const started=Promise.withResolvers(),release=Promise.withResolvers();
  let count=0;
  hooks.refresh=hooks.exchange=()=>{
    if(++count===3)started.resolve();
    return release.promise;
  };
  const pendingLogin=ticket('login','alpha',true);
  const refreshes=[post(drive,{},login),post(notes,{},login)];
  await started.promise;
  try{
    assert.deepEqual(await (await post(deletion,confirmation,login)).json(),{deleted:true,googleRevoked:true});
  }finally{release.resolve();}
  await pendingLogin;
  for(const pending of refreshes)assert.equal((await pending).status,403);
  assert.equal(db.prepare('SELECT count(*) AS n FROM ios_google_tickets').get().n,0);
  assert.equal(db.prepare('SELECT count(*) AS n FROM google_identities').get().n,0);
});

test('disconnect cancels the upstream request without restoring the locally deleted account',{timeout:15000},async t=>{
  const {hooks,native,deletion,post,cookie,ticket,proof,drive,revocations}=await deletionFixture(t);
  const login=cookie(await post(native,await ticket('login')));
  const confirmation=await proof();
  const entered=Promise.withResolvers(),aborted=Promise.withResolvers();
  hooks.revoke=signal=>{
    entered.resolve();
    signal.addEventListener('abort',()=>aborted.resolve(signal.reason.name),{once:true});
    return aborted.promise.then(()=>new Response(null,{status:503}));
  };
  const client=new AbortController();
  const pending=fetch(deletion,{method:'POST',signal:client.signal,body:JSON.stringify(confirmation),
    headers:{Origin:new URL(deletion).origin,'Content-Type':'application/json',Cookie:login}});
  await entered.promise;
  client.abort();
  await assert.rejects(pending,{name:'AbortError'});
  assert.equal(await aborted.promise,'AbortError');
  assert.equal((await post(drive,{},login)).status,401);
  assert.equal((await post(deletion,confirmation)).status,403);
  assert.equal(revocations.length,1);
});

test('a delayed anonymous browser page cannot undo deletion or authorize deletion of a new login',async t=>{
  const {begin,webLogin,restart,db,revocations,native,deletion,post,cookie,ticket,proof,drive}=await deletionFixture(t);
  // A clock timestamp alone cannot tell which of these actions came first.
  let now=Date.now();
  const clock=t.mock.method(Date,'now',()=>now);
  const login=cookie(await post(native,await ticket('login')));
  const oldWeb=await webLogin(),otherWeb=await webLogin();
  const oldNative=await begin('login'),otherNative=await begin('login'),oldDelete=await begin('delete');
  const legacy=await begin('login');
  const legacyFlow=createHash('sha256').update(legacy.callback.searchParams.get('state')).digest('base64url');
  assert.equal(db.prepare('DELETE FROM google_flow_order WHERE flow=?').run(legacyFlow).changes,1);
  assert.equal(db.prepare("SELECT count(*) AS n FROM google_flows WHERE owner='' AND session_id=''").get().n,6);
  assert.deepEqual(await (await post(deletion,await proof(),login)).json(),{deleted:true,googleRevoked:true});
  restart();
  const denied=await oldWeb('alpha');
  assert.match(denied.headers.get('location'),/google=failed$/);
  assert.equal(denied.headers.get('set-cookie').includes('write_session='),false);
  await ticket('login','alpha',true,oldNative);
  await ticket('login','alpha',true,legacy);
  await ticket('delete','alpha',true,oldDelete);
  for(const table of ['google_identities','ios_google_tickets','drive_grants']){
    assert.equal(db.prepare('SELECT count(*) AS n FROM '+table+' WHERE subject=?').get('alpha').n,0);
  }
  const accepted=await otherWeb('beta');
  assert.match(accepted.headers.get('location'),/google=login-drive$/);
  assert.ok(accepted.headers.get('set-cookie').includes('write_session='));
  const beta=cookie(await post(native,await ticket('login','beta',false,otherNative)));
  assert.equal((await post(drive,{},beta,'beta')).status,200);

  const late=await begin('delete'),otherDelete=await begin('delete');
  const current=cookie(await post(native,await ticket('login')));
  restart();
  await ticket('delete','alpha',true,late);
  const valid=await ticket('delete','beta',false,otherDelete);
  assert.deepEqual(await (await post(deletion,{...valid,subject:'beta'},beta,'beta')).json(),
    {deleted:true,googleRevoked:true});
  assert.equal((await post(drive,{},current)).status,200);
  assert.deepEqual(revocations.map(row=>row.form),[[['token','proof:alpha']],[['token','proof:beta']]]);
  const markers=db.prepare('SELECT marker FROM google_flow_order WHERE marker IS NOT NULL').all();
  assert.ok(markers.length>0 && markers.every(row=>/^[\w-]{43}$/.test(row.marker)));
  now+=600_001;
  restart();
  assert.equal(db.prepare('SELECT count(*) AS n FROM google_flow_order').get().n,0);
  clock.mock.restore();
});
