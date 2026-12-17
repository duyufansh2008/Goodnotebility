import assert from 'node:assert/strict';
import {randomBytes,createHash,randomUUID} from 'node:crypto';
import {once} from 'node:events';
import {createServer} from 'node:http';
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

test('account deletion requires fresh same-subject Google proof; never deletes Drive files',async t=>{
  const server=createServer((req,res)=>access.route(req,res).catch(error=>{
    res.statusCode=error.status || 500;res.end();
  }));
  server.listen(0,'127.0.0.1');
  await once(server,'listening');
  const origin='http://127.0.0.1:'+server.address().port;
  const {credentials}=makeAccounts({user:{username:'user',password:randomUUID()},admin:{username:'admin',password:randomUUID()}});
  const upstream=[];
  const access=openAccess({filename:':memory:',origin,credentials,
    google:{client_id:'ios-fixture',client_secret:randomUUID(),redirect_uris:[origin+'/write/api/auth/google/callback']},
    googleRequest:async (url,init)=>{
      upstream.push(url);
      if(url.endsWith('/userinfo')) return Response.json({sub:init.headers.Authorization.slice(7),email_verified:false});
      if(init.body.get('grant_type')==='refresh_token'){
        const [kind,user]=init.body.get('refresh_token').split(':');
        return Response.json({access_token:user,scope:'https://www.googleapis.com/auth/'+kind,expires_in:3600});
      }
      const [kind,user]=init.body.get('code').split(':');
      return Response.json({access_token:user,refresh_token:kind+':'+user,scope:'openid https://www.googleapis.com/auth/'+kind,expires_in:3600});
    }
  });
  t.after(()=>{access.close();server.close();});
  const native=origin+'/write/api/auth/google/ios',deletion=origin+'/write/api/account/delete';
  const session=origin+'/write/api/session',drive=origin+'/write/api/drive-token';
  const post=(url,body,cookie='',subject='alpha',source=origin)=>fetch(url,{method:'POST',redirect:'manual',
    headers:{Origin:source,'X-Write-Subject':subject,'Content-Type':'application/json',Cookie:cookie},body:JSON.stringify(body)});
  const cookie=response=>response.headers.get('set-cookie').split(';')[0];
  async function ticket(mode,user){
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
    callback.searchParams.set('code',(mode==='notability'?'drive.readonly':'drive.appdata')+':'+user);
    const auth=await fetch(callback,{redirect:'manual',headers:{Cookie:cookie(start)}});
    assert.equal(auth.status,303);
    assert.equal(auth.headers.get('set-cookie').includes('write_session='),false);
    const code=new URL(auth.headers.get('location')).searchParams.get('code');
    assert.ok(code);
    return {code,state,verifier};
  }
  const alpha=cookie(await post(native,await ticket('login','alpha')));
  const secondAlpha=cookie(await post(native,await ticket('login','alpha')));
  const beta=cookie(await post(native,await ticket('login','beta')));
  const notes=origin+'/write/api/notability-token';
  assert.equal((await post(native,await ticket('notability','alpha'),alpha)).status,200);
  assert.equal((await post(notes,{},alpha)).status,200);
  const ordinary=await ticket('login','alpha');
  assert.equal((await post(deletion,{...ordinary,subject:'alpha'},alpha)).status,403);
  const proof=await ticket('delete','alpha');
  assert.equal((await post(native,proof)).status,403);
  assert.equal((await post(deletion,{...proof,subject:'beta'},beta)).status,403);
  assert.equal((await post(deletion,{...proof,subject:'alpha',verifier:'x'.repeat(43)},alpha)).status,403);
  assert.equal((await post(deletion,{...proof,subject:'alpha'},alpha,'alpha','https://example.test')).status,403);
  assert.equal((await post(drive,{},alpha)).status,200);
  assert.deepEqual(await (await post(deletion,{...proof,subject:'alpha'})).json(),{deleted:true}); // also works for SDK-only native login (no app cookie)
  assert.equal((await post(deletion,{...proof,subject:'alpha'})).status,403);
  assert.equal((await post(native,ordinary)).status,403); // outstanding tickets from other sessions invalidated
  assert.deepEqual(await (await fetch(session,{headers:{Cookie:alpha}})).json(),{role:null});
  assert.deepEqual(await (await fetch(session,{headers:{Cookie:secondAlpha}})).json(),{role:null});
  assert.equal((await post(drive,{},alpha)).status,401);
  assert.equal((await post(drive,{},beta,'beta')).status,200);
  assert.ok(upstream.every(url=>/^https:\/\/(oauth2|openidconnect)\.googleapis\.com\//.test(url)));
});
