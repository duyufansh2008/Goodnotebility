// Offline fixture. No signing identity, Apple endpoint or system sign-in UI is used.
import assert from 'node:assert/strict';
import {generateKeyPairSync,randomBytes,sign} from 'node:crypto';
import {DatabaseSync} from 'node:sqlite';
import {openAppleIdentity} from '../../server/apple-identity.mjs';

const db=new DatabaseSync(':memory:');
db.exec('PRAGMA foreign_keys=ON');
const signing=generateKeyPairSync('rsa',{modulusLength:2048});
const service=generateKeyPairSync('ec',{namedCurve:'prime256v1'});
const issuer='https://appleid.apple.com',aud='bar.miles.MilesWrite',user='fixture.apple.student';
const enc=o=>Buffer.from(JSON.stringify(o)).toString('base64url');
function token(claims,header={}){
  const now=Math.floor(Date.now()/1000);
  const input=enc({kid:'fixture',alg:'RS256',...header})+'.'+enc({iss:issuer,aud,sub:user,iat:now-1,exp:now+90,...claims});
  return input+'.'+sign('RSA-SHA256',Buffer.from(input),signing.privateKey).toString('base64url');
}
const revoked=[];
let exchangeClaims={};
const apple=openAppleIdentity(db,{key:randomBytes(32),privateKey:service.privateKey,teamId:'fixture',keyId:'fixture'},async(url,options)=>{
  if(url===issuer+'/auth/keys')return Response.json({keys:[{...signing.publicKey.export({format:'jwk'}),kid:'fixture',alg:'RS256',use:'sig'}]});
  if(url===issuer+'/auth/token')return Response.json({id_token:token(exchangeClaims),refresh_token:'synthetic-refresh'});
  if(url===issuer+'/auth/revoke'){
    revoked.push(options.body.get('token'));
    return new Response(null,{status:200});
  }
  throw Error('Unexpected endpoint');
});
let id=0;
function request(purpose='login',workspace){
  const ch=apple.challenge({purpose,workspace},'fixture-'+(++id));
  return {ch,body:{purpose,state:ch.state,user,identityToken:token({nonce:ch.nonce}),authorizationCode:'fixture-code'}};
}
assert.equal(openAppleIdentity(db,undefined),undefined);
for(const bad of [{iss:'wrong'},{aud:'wrong'},{exp:1},{nonce:'unrelated'},{sub:'other'}]){
  const {ch,body}=request();
  await assert.rejects(()=>apple.complete({...body,identityToken:token({nonce:ch.nonce,...bad})}));
  await assert.rejects(()=>apple.complete(body)); // even a failed verification burns the challenge
}
{
  const {ch,body}=request();
  await assert.rejects(()=>apple.complete({...body,identityToken:token({nonce:ch.nonce},{alg:'none'})}));
}
exchangeClaims={sub:'different-student'};
await assert.rejects(()=>apple.complete(request().body));
exchangeClaims={};
const first=request(),a=await apple.complete(first.body);
assert.equal(apple.receipt(a,false).valid,true);
await assert.rejects(()=>apple.complete(first.body));
const b=await apple.complete(request().body);
assert.equal(b.workspace,a.workspace);
assert.notEqual(b.receipt,a.receipt);
assert.equal(apple.receipt(b,true).valid,false);
assert.equal(apple.receipt(a,false).valid,true);
await assert.rejects(()=>apple.complete(request('delete',randomBytes(32).toString('base64url')).body));
assert.equal(db.prepare('SELECT sealed FROM apple_local_accounts').get().sealed.includes('synthetic-refresh'),false);
assert.deepEqual(await apple.complete(request('delete',a.workspace).body),{deleted:true});
assert.equal(apple.receipt(a,false).valid,false);
await new Promise(resolve=>setImmediate(resolve));
assert.deepEqual(revoked,['synthetic-refresh']);
assert.equal(db.prepare('SELECT count(*) AS n FROM apple_local_accounts').get().n,0);
// New registration does not inherit the deleted workspace.
assert.notEqual((await apple.complete(request().body)).workspace,a.workspace);
db.close();
