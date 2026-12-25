import {createHash,createHmac,randomBytes,createCipheriv,createDecipheriv} from 'node:crypto';
import {setTimeout as delay} from 'node:timers/promises';
import {homePath,settingsPath,workspacePath} from '../shared/routes.ts';

const drive='https://www.googleapis.com/auth/drive.appdata';
const readonly='https://www.googleapis.com/auth/drive.readonly';
const flowLifetime=600_000;
const fail=(status,message)=>Object.assign(Error(message),{status});
const secret=()=>randomBytes(32).toString('base64url');
const hash=v=>createHash('sha256').update(v).digest('base64url');
export function googleAuth({db,web,origin,session,issue,adminEmail,request=fetch}){
  const callback=origin+'/write/api/auth/google/callback';
  if(!web?.client_secret || !web.client_id || !web.redirect_uris?.includes(callback))throw Error('Google OAuth 回调配置不匹配');
  const key=createHash('sha256').update('write-drive-grant:'+web.client_secret).digest();
  function seal(value,binding){
    const iv=randomBytes(12),cipher=createCipheriv('aes-256-gcm',key,iv);
    if(binding)cipher.setAAD(Buffer.from(binding));
    return Buffer.concat([iv,cipher.update(value),cipher.final(),cipher.getAuthTag()]).toString('base64');
  }
  function unseal(value,binding){
    const bytes=Buffer.from(value,'base64'),cipher=createDecipheriv('aes-256-gcm',key,bytes.subarray(0,12));
    if(binding)cipher.setAAD(Buffer.from(binding));
    cipher.setAuthTag(bytes.subarray(-16));return Buffer.concat([cipher.update(bytes.subarray(12,-16)),cipher.final()]).toString();
  }
  db.exec(`CREATE TABLE IF NOT EXISTS google_flows(state TEXT PRIMARY KEY,browser TEXT,verifier TEXT,owner TEXT,session_id TEXT,expires INTEGER);
    CREATE TABLE IF NOT EXISTS google_flow_order (
      seq INTEGER PRIMARY KEY AUTOINCREMENT,
      flow TEXT UNIQUE REFERENCES google_flows(state) ON DELETE CASCADE,
      marker TEXT UNIQUE, expires INTEGER NOT NULL,
      CHECK ((flow IS NULL) <> (marker IS NULL))
    );
    CREATE TABLE IF NOT EXISTS ios_google_flows (
      flow TEXT PRIMARY KEY REFERENCES google_flows(state) ON DELETE CASCADE,
      challenge TEXT NOT NULL, nonce TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS ios_google_tickets (
      ticket TEXT PRIMARY KEY, challenge TEXT NOT NULL, nonce TEXT NOT NULL,
      subject TEXT NOT NULL, role TEXT NOT NULL, grant TEXT NOT NULL, expires INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS notability_grants(subject TEXT PRIMARY KEY,refresh TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS drive_grants(subject TEXT PRIMARY KEY,refresh TEXT NOT NULL);`);
  // The existing 60-second ticket is the only place to keep a deletion token.
  // Remove abandoned proofs even if there is no next sign-in.
  let cleanup;
  function expireProofs(){
    clearTimeout(cleanup);
    cleanup=undefined;
    let wait=5000;
    try{
      const now=Date.now();
      db.prepare('DELETE FROM ios_google_tickets WHERE expires<=?').run(now);
      db.prepare('DELETE FROM google_flow_order WHERE expires<=?').run(now);
      const next=db.prepare(`SELECT min(expires) AS deadline FROM (
        SELECT expires FROM ios_google_tickets WHERE role='delete'
        UNION ALL SELECT expires FROM google_flow_order WHERE marker IS NOT NULL)`).get().deadline;
      if(next===null)return;
      wait=Math.max(1,next-now);
    }catch{/* Retry cleanup on a busy database. Redemption always checks the deadline. */}
    cleanup=setTimeout(expireProofs,wait).unref();
  }
  expireProofs();
  const revoking=new Map();
  let exchanges=0;
  // Anonymous pages have no owner until Google returns sub. Order their starts
  // and account changes in SQLite, including same-millisecond events and restarts.
  // A marker contains neither a credential nor the plaintext account identifier.
  const marker=(kind,subject)=>createHmac('sha256',key).update('flow:'+kind+':'+subject).digest('base64url');
  function recordChange(kind,subject){
    db.prepare('INSERT OR REPLACE INTO google_flow_order(marker,expires) VALUES(?,?)')
      .run(marker(kind,subject),Date.now()+flowLifetime);
    if(!cleanup)cleanup=setTimeout(expireProofs,flowLifetime).unref();
  }
  function superseded(seq,subject,deleting){
    return !!db.prepare('SELECT 1 FROM google_flow_order WHERE marker IN (?,?) AND seq>?')
      .get(marker('deleted',subject),deleting?marker('authorized',subject):null,seq);
  }
  function close(){
    clearTimeout(cleanup);
    for(const attempt of revoking.values())attempt.abort();
  }
  function newAuthorization(subject){
    revoking.get(subject)?.abort();
    recordChange('authorized',subject);
    db.prepare("DELETE FROM ios_google_tickets WHERE role='delete' AND subject=?").run(subject);
  }
  const cookie='; Path=/write/api/auth/google/; HttpOnly; SameSite=Lax'+(origin.startsWith('https:')?'; Secure':'');
  async function exchange(params){
    const result=await request('https://oauth2.googleapis.com/token',{method:'POST',redirect:'error',signal:AbortSignal.timeout(12000),
      body:new URLSearchParams({...params,client_id:web.client_id,client_secret:web.client_secret})});
    if(!result.ok)throw fail(result.status===400?403:503,'Google 授权需要重新连接');
    return result.json();
  }
  function granted(s){return s && s.subject!=='admin' && !!db.prepare('SELECT 1 FROM drive_grants WHERE subject=?').get(s.subject);}
  function notesGranted(s){return s && s.subject!=='admin' && !!db.prepare('SELECT 1 FROM notability_grants WHERE subject=?').get(s.subject);}
  function saveGrant(subject,tokens){
    if(!tokens.scope?.split(' ').includes(drive))return false;
    if(typeof tokens.refresh_token==='string' && tokens.refresh_token)
      db.prepare('INSERT OR REPLACE INTO drive_grants VALUES(?,?)').run(subject,seal(tokens.refresh_token));
    return granted({subject});
  }
  function forget(subject,notes=false){
    db.prepare(notes?'DELETE FROM notability_grants WHERE subject=?':'DELETE FROM drive_grants WHERE subject=?').run(subject);
  }
  async function start(req,res,mode,subject,native=false){
    const s=session(req);
    const notes=mode==='notability',deleting=native && mode==='delete';
    const bind=mode!=='login' && !native;
    if(bind && ((!notes && mode!=='drive') || !s || s.subject==='admin' || s.subject!==subject))throw fail(403,'请重新确认当前 Google 账户');
    // The purpose is part of the hashed, single-use state. It cannot be switched at callback.
    const state=(deleting?'delete.':notes?'notes.':'')+secret(),browser=secret(),verifier=secret(),now=Date.now();
    db.prepare('DELETE FROM google_flows WHERE expires<=?').run(now);
    if(db.prepare('SELECT COUNT(*) AS n FROM google_flows').get().n>=4096)throw fail(429,'请稍后重试');
    const digest=hash(state),expires=now+flowLifetime;
    db.prepare('INSERT INTO google_flows VALUES(?,?,?,?,?,?)').run(digest,hash(browser),verifier,bind?s.subject:'',s?.id || '',expires);
    db.prepare('INSERT INTO google_flow_order(flow,expires) VALUES(?,?)').run(digest,expires);
    res.setHeader('Set-Cookie','write_google_flow='+browser+'; Max-Age=600'+cookie);
    const url=new URL('https://accounts.google.com/o/oauth2/v2/auth');
    url.search=new URLSearchParams({client_id:web.client_id,redirect_uri:callback,response_type:'code',state,
      code_challenge:hash(verifier),code_challenge_method:'S256',access_type:deleting?'online':'offline',
      scope:deleting?'openid':notes?'openid '+readonly:mode==='drive'?'openid '+drive:'openid email '+drive,
      ...(bind?{prompt:'consent',login_hint:s.subject}:{prompt:deleting?'select_account':'select_account consent'})}).toString();
    return {url:url.href};
  }
  // The system browser and URLSession have separate cookie jars. Do not
  // transfer cookies via the redirect or give the browser a native login.
  const proofPattern=/^[a-zA-Z0-9_-]{43}$/;
  async function beginNative(req,res,url){
    const challenge=url.searchParams.get('challenge'),nonce=url.searchParams.get('state');
    if(!proofPattern.test(challenge) || !proofPattern.test(nonce))throw fail(400,'无效的授权请求');
    const mode=url.searchParams.get('mode');
    const {url:location}=await start(req,res,mode==='delete'?'delete':mode==='notability'?'notability':'login',undefined,true);
    const flow=hash(new URL(location).searchParams.get('state'));
    db.prepare('INSERT INTO ios_google_flows VALUES(?,?,?)').run(flow,challenge,nonce);
    res.writeHead(303,{Location:location,'Referrer-Policy':'no-referrer'});res.end();
  }
  function completeNative(req,res,input){
    const {code,state,verifier}=input ?? {};
    if(![code,state,verifier].every(x=>typeof x==='string' && proofPattern.test(x)))
      throw fail(400,'无效的授权请求');
    // Delete only on a complete match. Intercepting the private URL scheme
    // is insufficient both to exchange the ticket and to invalidate it.
    const login=db.prepare("DELETE FROM ios_google_tickets WHERE ticket=? AND nonce=? AND challenge=? AND expires>? AND role<>'delete' RETURNING *")
      .get(hash(code),state,hash(verifier),Date.now());
    if(!login)throw fail(403,'授权已失效，请重新登录');
    if(login.role==='notability'){
      const s=session(req);
      if(!s || !login.grant || s.subject!==login.subject || s.subject!==req.headers['x-write-subject'])
        throw fail(403,'授权账户与画板账户不同');
      newAuthorization(s.subject);
      db.prepare('INSERT OR REPLACE INTO notability_grants VALUES(?,?)').run(s.subject,login.grant);
      return s;
    }
    newAuthorization(login.subject);
    if(login.grant)db.prepare('INSERT OR REPLACE INTO drive_grants VALUES(?,?)').run(login.subject,login.grant);
    return issue(req,res,login.role,login.subject);
  }
  // Google revokes the user's entire project grant across all client IDs.
  // A durable retry could disconnect a later, server-invisible native SDK login.
  async function revoke(ticket,res){
    const {subject,grant}=ticket;
    if(!grant || res.destroyed)return false;
    const attempt=new AbortController(),stop=()=>attempt.abort();
    revoking.get(subject)?.abort();
    revoking.set(subject,attempt);
    res.once('close',stop);
    try{
      const token=unseal(grant,'delete:'+subject+':'+ticket.ticket);
      for(let pass=0;pass<2;pass++){
        if(attempt.signal.aborted)return false;
        let wait=250;
        try{
          const response=await request('https://oauth2.googleapis.com/revoke',{
            method:'POST',redirect:'error',body:new URLSearchParams({token}),
            headers:{'Content-Type':'application/x-www-form-urlencoded'},
            signal:AbortSignal.any([attempt.signal,AbortSignal.timeout(4000)])
          });
          void response.body?.cancel().catch(()=>{});
          if(attempt.signal.aborted)return false;
          if(response.status===200)return true;
          if(response.status!==429 && !(response.status>=500 && response.status<=599))return false;
          const retry=response.headers.get('retry-after');
          if(retry!==null){
            if(!/^[01]$/.test(retry))return false;
            wait=Math.max(wait,Number(retry)*1000);
          }
        }catch{/* Transport failure: no upstream response body or token in diagnostics. */}
        if(pass===0){
          await delay(wait,undefined,{signal:attempt.signal});
          // A callback with an unknown subject may represent a new grant.
          if(exchanges)return false;
        }
      }
    }catch{/* Cancellation or unreadable credentials cannot undo local deletion. */}
    finally{
      res.off('close',stop);
      if(revoking.get(subject)===attempt)revoking.delete(subject);
    }
    return false;
  }
  // An app session, user-supplied subject, or an ordinary OAuth login ticket
  // cannot authorize deletion. A fresh deletion-only Google exchange is required.
  async function completeDelete(req,res,input){
    const {code,state,verifier,subject}=input ?? {};
    if(![code,state,verifier].every(value=>typeof value==='string' && proofPattern.test(value)) ||
      typeof subject!=='string' || !/^[\w-]{1,128}$/.test(subject) || subject==='admin')
      throw fail(400,'无效的删除确认');
    const claimed=req.headers['x-write-subject'],current=session(req);
    if((claimed!==undefined && claimed!==subject) || (current && current.subject!==subject))
      throw fail(403,'确认已过期或 Google 账户不匹配');
    let ticket;
    db.exec('BEGIN IMMEDIATE');
    try{
      ticket=db.prepare("DELETE FROM ios_google_tickets WHERE ticket=? AND nonce=? AND challenge=? AND expires>? AND role='delete' AND subject=? RETURNING ticket,subject,grant")
        .get(hash(code),state,hash(verifier),Date.now(),subject);
      if(!ticket)throw fail(403,'确认已过期或 Google 账户不匹配');
      db.prepare('DELETE FROM google_flows WHERE owner=? OR session_id IN (SELECT token FROM google_identities WHERE subject=?)').run(subject,subject);
      db.prepare('DELETE FROM ios_google_tickets WHERE subject=?').run(subject);
      forget(subject);
      forget(subject,true);
      db.prepare('DELETE FROM sessions WHERE token IN (SELECT token FROM google_identities WHERE subject=?)').run(subject);
      recordChange('deleted',subject);
      db.exec('COMMIT');
    }catch(error){db.exec('ROLLBACK');throw error;}
    return {deleted:true,googleRevoked:await revoke(ticket,res)};
  }

  async function finish(req,res,url){
    const state=url.searchParams.get('state') || '',digest=hash(state);
    const notes=state.startsWith('notes.'),deleting=state.startsWith('delete.');
    const native=db.prepare('SELECT * FROM ios_google_flows WHERE flow=?').get(digest);
    // Read before consuming the single-use flow (which cascades to its order row).
    // A legacy page predates every recorded change.
    const seq=db.prepare('SELECT seq FROM google_flow_order WHERE flow=?').get(digest)?.seq ?? 0;
    const flow=db.prepare('DELETE FROM google_flows WHERE state=? AND browser=? AND expires>? RETURNING *').get(
      digest,hash(/(?:^|;\s*)write_google_flow=([\w-]+)/.exec(req.headers.cookie || '')?.[1] || ''),Date.now());
    const clear='write_google_flow=; Max-Age=0'+cookie;
    res.setHeader('Set-Cookie',clear);res.setHeader('Referrer-Policy','no-referrer');
    let result='failed';
    exchanges++;
    try{
      if(!flow || (deleting && !native))throw Error();
      if(url.searchParams.has('error'))result='cancelled';
      else{
        const code=url.searchParams.get('code');
        if(!code || code.length>4096 || (session(req)?.id || '')!==flow.session_id)throw Error();
        const tokens=await exchange({grant_type:'authorization_code',code,redirect_uri:callback,code_verifier:flow.verifier});
        if(typeof tokens.access_token!=='string' || !tokens.access_token || tokens.access_token.length>4096)throw Error();
        const user=await request('https://openidconnect.googleapis.com/v1/userinfo',{headers:{Authorization:'Bearer '+tokens.access_token},redirect:'error',signal:AbortSignal.timeout(12000)});
        const identity=user.ok && await user.json();
        const sub=identity?.sub;
        if(typeof sub!=='string' || sub==='admin' || !/^[\w-]{1,128}$/.test(sub) ||
          flow.expires<=Date.now() || superseded(seq,sub,deleting) || (session(req)?.id || '')!==flow.session_id)throw Error();
        if(!deleting)newAuthorization(sub);
        const noteGrant=notes && tokens.scope?.split(' ').includes(readonly) &&
          typeof tokens.refresh_token==='string' && tokens.refresh_token?seal(tokens.refresh_token):'';
        if(notes && !noteGrant)result='permission';
        else if(flow.owner){
          const s=session(req);
          if(flow.owner!==sub || s?.id!==flow.session_id || s.subject!==sub)result='account';
          else if(notes){
            db.prepare('INSERT OR REPLACE INTO notability_grants VALUES(?,?)').run(sub,noteGrant);
            result='notability';
          }else result=saveGrant(sub,tokens)?'drive':'permission';
        }else{
          const admin=adminEmail && identity.email_verified===true && typeof identity.email==='string' &&
            identity.email.toLowerCase()===adminEmail;
          if(native){
            const ticket=secret(),now=Date.now(),id=hash(ticket);
            let grant='';
            if(deleting)grant=seal(tokens.access_token,'delete:'+sub+':'+id);
            else if(notes)grant=noteGrant;
            else if(tokens.scope?.split(' ').includes(drive) && typeof tokens.refresh_token==='string' && tokens.refresh_token)
              grant=seal(tokens.refresh_token);
            db.prepare('DELETE FROM ios_google_tickets WHERE expires<=?').run(now);
            if(db.prepare('SELECT COUNT(*) AS n FROM ios_google_tickets').get().n>=4096)throw Error();
            db.prepare('INSERT INTO ios_google_tickets VALUES(?,?,?,?,?,?,?)')
              .run(id,native.challenge,native.nonce,sub,deleting?'delete':notes?'notability':admin?'admin':'user',grant,now+60000);
            if(deleting)expireProofs();
            res.writeHead(303,{Location:'mileswrite://oauth/complete?'+new URLSearchParams({code:ticket,state:native.nonce})});
            res.end();return;
          }
          const sync=saveGrant(sub,tokens);
          issue(req,res,admin?'admin':'user',sub,clear);
          result=sync?'login-drive':'login-local';
        }
      }
    }catch{/* Keep authorization codes, tokens and Google responses out of logs and URLs. */}
    finally{exchanges--;}
    if(native && flow){
      res.writeHead(303,{Location:'mileswrite://oauth/complete?'+new URLSearchParams({error:result,state:native.nonce})});
      res.end();return;
    }
    if(notes && flow?.owner){
      res.writeHead(303,{Location:workspacePath+'?google='+(result==='notability'?result:'notes-'+result)});res.end();return;
    }
    const landing=flow?.owner?settingsPath:result.startsWith('login-')?workspacePath:homePath;
    res.writeHead(303,{Location:landing+'?google='+result});res.end();
  }
  async function token(req,s,notes=false){
    const grant=db.prepare(notes?'SELECT refresh FROM notability_grants WHERE subject=?':'SELECT refresh FROM drive_grants WHERE subject=?');
    const row=grant.get(s.subject);
    if(notes && !row)return {authorize:true};
    if(!row)throw fail(403,'请重新授权 Google Drive');
    let result;
    try{result=await exchange({grant_type:'refresh_token',refresh_token:unseal(row.refresh)});}
    catch(error){if(notes && error.status===403)return {authorize:true};throw error;}
    if(session(req)?.id!==s.id || grant.get(s.subject)?.refresh!==row.refresh)throw fail(403,'Google 账户已经切换');
    if(notes && !result.scope?.split(' ').includes(readonly))return {authorize:true};
    if(!result.access_token || !result.scope?.split(' ').includes(notes?readonly:drive))throw fail(403,'未获得 Google Drive 权限');
    return {subject:s.subject,token:result.access_token,expires:Date.now()+Number(result.expires_in)*1000};
  }
  return {start,finish,beginNative,completeNative,completeDelete,granted,notesGranted,token,forget,close};
}
