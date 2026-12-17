// Apple-only, native identity for local notebooks. Never issues a site cookie or Google grant.
import {createCipheriv,createDecipheriv,createHash,createPrivateKey,createPublicKey,randomBytes,sign,verify} from 'node:crypto';
import {readFileSync} from 'node:fs';

const issuer='https://appleid.apple.com', audience='bar.miles.MilesWrite';
const sha=s=>createHash('sha256').update(s).digest('hex');
const random=()=>randomBytes(32).toString('base64url');
const enc=o=>Buffer.from(JSON.stringify(o)).toString('base64url');
const fail=(status,message)=>Object.assign(new Error(message),{status});
const invalid=()=>fail(401,'Apple 身份验证未完成，请重试。');
const unavailable=()=>fail(503,'Apple 登录暂不可用。');
const opaque=s=>typeof s==='string' && /^[A-Za-z0-9_-]{43}$/.test(s);
const credential=s=>typeof s==='string' && s.length>0 && s.length<=4096;
const json=s=>JSON.parse(Buffer.from(s,'base64url').toString('utf8'));
export function appleConfiguration(env=process.env){
  if(env.WRITE_APPLE_SIGN_IN!=='1' || !env.CREDENTIALS_DIRECTORY)return;
  try{
    const c=JSON.parse(readFileSync(env.CREDENTIALS_DIRECTORY+'/apple-native','utf8'));
    if(c.clientId!==audience || !/^[A-Z0-9]{10}$/.test(c.teamId) || !/^[A-Z0-9]{10}$/.test(c.keyId) ||
       typeof c.encryptionKey!=='string' || !/^[0-9a-f]{64}$/.test(c.encryptionKey))return;
    const privateKey=createPrivateKey(c.privateKey);
    if(privateKey.asymmetricKeyType!=='ec' || privateKey.asymmetricKeyDetails?.namedCurve!=='prime256v1')return;
    return {teamId:c.teamId,keyId:c.keyId,privateKey,key:Buffer.from(c.encryptionKey,'hex')};
  }catch{return;}
}
export function openAppleIdentity(db,config,request=fetch){
  if(!config)return;
  const {key,privateKey,teamId,keyId}=config;
  db.exec(`CREATE TABLE IF NOT EXISTS apple_local_accounts (
    principal TEXT PRIMARY KEY, workspace TEXT NOT NULL UNIQUE, sealed TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS apple_local_receipts (
    token TEXT PRIMARY KEY, workspace TEXT NOT NULL REFERENCES apple_local_accounts(workspace) ON DELETE CASCADE, expires INTEGER NOT NULL);
    CREATE INDEX IF NOT EXISTS apple_receipt_workspace ON apple_local_receipts(workspace);
    CREATE TABLE IF NOT EXISTS apple_revocations (
    principal TEXT PRIMARY KEY, workspace TEXT NOT NULL, sealed TEXT NOT NULL, retry INTEGER NOT NULL);`);
  const challenges=new Map(), rates=new Map(), busyIdentities=new Set();
  let keys=[],validUntil=0,nextRefresh=0,pendingKeys,running=false,inFlight=0;

  async function publicKey(kid){
    const now=Date.now(), find=()=>keys.find(j=>j.kid===kid && j.kty==='RSA' && j.alg==='RS256' && j.use==='sig');
    if(now>=validUntil || !find()){
      // One request per rotation window, including unknown key IDs.
      if(!pendingKeys && now>=nextRefresh){
        nextRefresh=now+30_000;
        pendingKeys=(async()=>{
          const r=await request(issuer+'/auth/keys',{redirect:'error',signal:AbortSignal.timeout(5000)});
          if(!r.ok)throw unavailable();
          const data=await r.json();
          if(!Array.isArray(data.keys) || data.keys.length>64)throw unavailable();
          keys=data.keys; validUntil=Date.now()+3600_000;
        })().finally(()=>{pendingKeys=undefined;});
      }
      if(pendingKeys)await pendingKeys;
    }
    const jwk=find();
    if(Date.now()>=validUntil || !jwk)throw invalid();
    return createPublicKey({key:jwk,format:'jwk'});
  }
  async function identity(token,nonce){
    if(typeof token!=='string' || token.length>16_384 || !/^[\w-]+\.[\w-]+\.[\w-]+$/.test(token))throw invalid();
    const [h,p,s]=token.split('.');
    let header,claims;
    try{header=json(h);claims=json(p);}catch{throw invalid();}
    if(header?.alg!=='RS256' || typeof header.kid!=='string' || header.kid.length>128 || header.crit ||
       !verify('RSA-SHA256',Buffer.from(h+'.'+p),await publicKey(header.kid),Buffer.from(s,'base64url')))throw invalid();
    const now=Math.floor(Date.now()/1000);
    if(claims?.iss!==issuer || claims.aud!==audience || !Number.isSafeInteger(claims.exp) || claims.exp<=now ||
       (claims.nbf!==undefined && (!Number.isSafeInteger(claims.nbf) || claims.nbf>now+60)) ||
       !Number.isSafeInteger(claims.iat) || claims.iat>now+60 || claims.exp<=claims.iat ||
       typeof claims.sub!=='string' || !/^[A-Za-z0-9._-]{1,255}$/.test(claims.sub) ||
       (nonce!==undefined && claims.nonce!==nonce))throw invalid();
    return claims;
  }
  function clientSecret(){
    const iat=Math.floor(Date.now()/1000);
    const unsigned=enc({alg:'ES256',kid:keyId})+'.'+enc({iss:teamId,iat,exp:iat+300,aud:issuer,sub:audience});
    return unsigned+'.'+sign('sha256',Buffer.from(unsigned),{key:privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url');
  }
  async function post(path,fields){
    return await request(issuer+path,{method:'POST',redirect:'error',signal:AbortSignal.timeout(8000),
      body:new URLSearchParams({client_id:audience,client_secret:clientSecret(),...fields})});
  }
  function seal(workspace,token){
    const iv=randomBytes(12),cipher=createCipheriv('aes-256-gcm',key,iv);
    cipher.setAAD(Buffer.from(workspace));
    return Buffer.concat([iv,cipher.update(token,'utf8'),cipher.final(),cipher.getAuthTag()]).toString('base64');
  }
  function unseal({workspace,sealed}){
    const b=Buffer.from(sealed,'base64'),c=createDecipheriv('aes-256-gcm',key,b.subarray(0,12));
    c.setAAD(Buffer.from(workspace)); c.setAuthTag(b.subarray(-16));
    return Buffer.concat([c.update(b.subarray(12,-16)),c.final()]).toString('utf8');
  }
  // Main account data is removed immediately; only the minimum encrypted grant
  // remains while Apple is unavailable. The durable queue resumes after restart.
  async function drain(){
    if(running)return; running=true;
    try{
      for(const row of db.prepare('SELECT * FROM apple_revocations WHERE retry<=? ORDER BY retry LIMIT 8').all(Date.now())){
        db.prepare('UPDATE apple_revocations SET retry=? WHERE principal=?').run(Date.now()+300_000,row.principal);
        try{
          const r=await post('/auth/revoke',{token:unseal(row),token_type_hint:'refresh_token'});
          if(!r.ok){await r.body?.cancel();continue;}
          await r.body?.cancel();
          db.prepare('DELETE FROM apple_revocations WHERE principal=? AND workspace=?').run(row.principal,row.workspace);
        }catch{/* Do not log the token; preserve the row for a later retry. */}
      }
    }finally{running=false;}
  }
  // The service uses a single process. Restart invalidates open challenges, never completed deletions.
  const timer=setInterval(()=>{void drain().catch(()=>{});},60_000); timer.unref();
  function challenge(data,ip){
    const now=Date.now();
    for(const [k,v] of challenges)if(v.until<=now)challenges.delete(k);
    for(const [k,v] of rates)if(v.until<=now)rates.delete(k);
    if(data?.purpose!=='login' && data?.purpose!=='delete')throw invalid();
    if(data.purpose==='delete' && !opaque(data.workspace))throw invalid();
    const rate=rates.get(ip) ?? {count:0,until:now+60_000};
    if(rate.count>=12 || challenges.size>=1024 || rates.size>=2048)throw fail(429,'请稍后再试。');
    rate.count++;rates.set(ip,rate);
    const state=random(),nonce=random();
    challenges.set(state,{nonce,until:now+180_000,purpose:data.purpose,workspace:data.purpose==='delete'?data.workspace:null});
    return {state,nonce};
  }
  const account=principal=>db.prepare('SELECT * FROM apple_local_accounts WHERE principal=?').get(principal);
  const deleting=principal=>db.prepare('SELECT 1 FROM apple_revocations WHERE principal=?').get(principal);
  async function complete(data){
    const proof=challenges.get(data?.state);
    if(!proof || proof.until<=Date.now() || proof.purpose!==data.purpose)throw invalid();
    challenges.delete(data.state); // consume synchronously, before signature verification or any I/O
    if(inFlight>=12)throw fail(429,'请稍后再试。');
    inFlight++;
    let locked;
    try{
      const verified=await identity(data.identityToken,proof.nonce);
      if(verified.sub!==data.user)throw invalid();
      const principal=sha(issuer+'\0'+verified.sub);
      // Serialize exchanges/deletion for the same identity, not every student.
      if(busyIdentities.has(principal))throw fail(409,'Apple 登录请求正在进行。');
      busyIdentities.add(principal); locked=principal;
      const existing=account(principal);
      if(proof.purpose==='delete'){
        if(!existing)return {deleted:true}; // same freshly verified identity, previous response may have been lost
        if(existing.workspace!==proof.workspace)throw invalid();
        db.exec('BEGIN IMMEDIATE');
        try{
          db.prepare('INSERT INTO apple_revocations VALUES (?,?,?,0)').run(principal,existing.workspace,existing.sealed);
          db.prepare('DELETE FROM apple_local_receipts WHERE workspace=?').run(existing.workspace);
          db.prepare('DELETE FROM apple_local_accounts WHERE principal=?').run(principal);
          db.exec('COMMIT');
        }catch(e){db.exec('ROLLBACK');throw e;}
        void drain().catch(()=>{});
        return {deleted:true};
      }
      if(deleting(principal))throw unavailable();
      if(!credential(data.authorizationCode))throw invalid();
      if(verified.c_hash!==undefined){
        const hash=createHash('sha256').update(data.authorizationCode).digest().subarray(0,16).toString('base64url');
        if(hash!==verified.c_hash)throw invalid();
      }
      const res=await post('/auth/token',{grant_type:'authorization_code',code:data.authorizationCode});
      if(!res.ok){await res.body?.cancel();throw invalid();}
      const grant=await res.json();
      const exchanged=await identity(grant.id_token);
      if(exchanged.sub!==verified.sub || (exchanged.nonce!==undefined && exchanged.nonce!==proof.nonce) ||
         !credential(grant.refresh_token))throw invalid();
      // Do not resurrect a workspace that disappeared during the exchange.
      if(deleting(principal) || account(principal)?.workspace!==existing?.workspace)throw invalid();
      const workspace=existing?.workspace ?? random();
      const receipt=random();
      db.exec('BEGIN IMMEDIATE');
      try{
        db.prepare('INSERT INTO apple_local_accounts VALUES (?,?,?) ON CONFLICT(principal) DO UPDATE SET sealed=excluded.sealed')
          .run(principal,workspace,seal(workspace,grant.refresh_token));
        db.prepare('DELETE FROM apple_local_receipts WHERE expires<=?').run(Date.now());
        db.prepare('INSERT INTO apple_local_receipts VALUES (?,?,?)').run(sha(receipt),workspace,Date.now()+12*3600_000);
        db.exec('COMMIT');
      }catch(e){db.exec('ROLLBACK');throw e;}
      return {workspace,receipt};
    }finally{if(locked)busyIdentities.delete(locked);inFlight--;}
  }
  function receipt(data,logout){
    if(!opaque(data?.receipt) || !opaque(data.workspace))throw invalid();
    const hash=sha(data.receipt);
    if(logout){
      db.prepare('DELETE FROM apple_local_receipts WHERE token=? AND workspace=?').run(hash,data.workspace);
      return {valid:false};
    }
    return {valid:!!db.prepare('SELECT 1 FROM apple_local_receipts WHERE token=? AND workspace=? AND expires>?')
      .get(hash,data.workspace,Date.now())};
  }
  return {challenge,complete,receipt};
}
