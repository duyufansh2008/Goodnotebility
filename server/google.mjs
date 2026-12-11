import {createHash,randomBytes,createCipheriv,createDecipheriv} from 'node:crypto';
import {homePath,settingsPath,workspacePath} from '../src/routes.ts';

const drive='https://www.googleapis.com/auth/drive.appdata';
const fail=(status,message)=>Object.assign(Error(message),{status});
const secret=()=>randomBytes(32).toString('base64url');
const hash=v=>createHash('sha256').update(v).digest('base64url');
export function googleAuth({db,web,origin,session,issue,adminEmail,request=fetch}){
  const callback=origin+'/write/api/auth/google/callback';
  if(!web?.client_secret || !web.client_id || !web.redirect_uris?.includes(callback))throw Error('Google OAuth 回调配置不匹配');
  const key=createHash('sha256').update('write-drive-grant:'+web.client_secret).digest();
  function seal(value){
    const iv=randomBytes(12),cipher=createCipheriv('aes-256-gcm',key,iv);
    return Buffer.concat([iv,cipher.update(value),cipher.final(),cipher.getAuthTag()]).toString('base64');
  }
  function unseal(value){
    const bytes=Buffer.from(value,'base64'),cipher=createDecipheriv('aes-256-gcm',key,bytes.subarray(0,12));
    cipher.setAuthTag(bytes.subarray(-16));return Buffer.concat([cipher.update(bytes.subarray(12,-16)),cipher.final()]).toString();
  }
  db.exec(`CREATE TABLE IF NOT EXISTS google_flows(state TEXT PRIMARY KEY,browser TEXT,verifier TEXT,owner TEXT,session_id TEXT,expires INTEGER);
    CREATE TABLE IF NOT EXISTS drive_grants(subject TEXT PRIMARY KEY,refresh TEXT NOT NULL);`);
  const cookie='; Path=/write/api/auth/google/; HttpOnly; SameSite=Lax'+(origin.startsWith('https:')?'; Secure':'');
  async function exchange(params){
    const result=await request('https://oauth2.googleapis.com/token',{method:'POST',redirect:'error',signal:AbortSignal.timeout(12000),
      body:new URLSearchParams({...params,client_id:web.client_id,client_secret:web.client_secret})});
    if(!result.ok)throw fail(result.status===400?403:503,'Google 授权需要重新连接');
    return result.json();
  }
  function granted(s){return s && s.subject!=='admin' && !!db.prepare('SELECT 1 FROM drive_grants WHERE subject=?').get(s.subject);}
  function saveGrant(subject,tokens){
    if(!tokens.scope?.split(' ').includes(drive))return false;
    if(typeof tokens.refresh_token==='string' && tokens.refresh_token)
      db.prepare('INSERT OR REPLACE INTO drive_grants VALUES(?,?)').run(subject,seal(tokens.refresh_token));
    return granted({subject});
  }
  function forget(subject){db.prepare('DELETE FROM drive_grants WHERE subject=?').run(subject);}
  async function start(req,res,mode,subject){
    const s=session(req);
    if(mode!=='login' && (mode!=='drive' || !s || s.subject==='admin' || s.subject!==subject))throw fail(403,'请重新确认当前 Google 账户');
    const state=secret(),browser=secret(),verifier=secret(),now=Date.now();
    db.prepare('DELETE FROM google_flows WHERE expires<=?').run(now);
    if(db.prepare('SELECT COUNT(*) AS n FROM google_flows').get().n>=4096)throw fail(429,'请稍后重试');
    db.prepare('INSERT INTO google_flows VALUES(?,?,?,?,?,?)').run(hash(state),hash(browser),verifier,mode==='drive'?s.subject:'',s?.id || '',now+600000);
    res.setHeader('Set-Cookie','write_google_flow='+browser+'; Max-Age=600'+cookie);
    const url=new URL('https://accounts.google.com/o/oauth2/v2/auth');
    url.search=new URLSearchParams({client_id:web.client_id,redirect_uri:callback,response_type:'code',state,
      code_challenge:hash(verifier),code_challenge_method:'S256',access_type:'offline',
      scope:mode==='drive'?'openid '+drive:'openid email '+drive,
      ...(mode==='drive'?{prompt:'consent',login_hint:s.subject}:{prompt:'select_account consent'})}).toString();
    return {url:url.href};
  }
  async function finish(req,res,url){
    const flow=db.prepare('DELETE FROM google_flows WHERE state=? AND browser=? AND expires>? RETURNING *').get(
      hash(url.searchParams.get('state') || ''),hash(/(?:^|;\s*)write_google_flow=([\w-]+)/.exec(req.headers.cookie || '')?.[1] || ''),Date.now());
    const clear='write_google_flow=; Max-Age=0'+cookie;
    res.setHeader('Set-Cookie',clear);res.setHeader('Referrer-Policy','no-referrer');
    let result='failed';
    try{
      if(!flow)throw Error();
      if(url.searchParams.has('error'))result='cancelled';
      else{
        const code=url.searchParams.get('code');
        if(!code || code.length>4096 || (session(req)?.id || '')!==flow.session_id)throw Error();
        const tokens=await exchange({grant_type:'authorization_code',code,redirect_uri:callback,code_verifier:flow.verifier});
        const user=await request('https://openidconnect.googleapis.com/v1/userinfo',{headers:{Authorization:'Bearer '+tokens.access_token},redirect:'error',signal:AbortSignal.timeout(12000)});
        const identity=user.ok && await user.json();
        const sub=identity?.sub;
        if(typeof sub!=='string' || sub==='admin' || !/^[\w-]{1,128}$/.test(sub))throw Error();
        if(flow.owner){
          const s=session(req);
          if(flow.owner!==sub || s?.id!==flow.session_id || s.subject!==sub)result='account';
          else result=saveGrant(sub,tokens)?'drive':'permission';
        }else{
          const admin=adminEmail && identity.email_verified===true && typeof identity.email==='string' &&
            identity.email.toLowerCase()===adminEmail;
          const sync=saveGrant(sub,tokens);
          issue(req,res,admin?'admin':'user',sub,clear);
          result=sync?'login-drive':'login-local';
        }
      }
    }catch{/* Keep authorization codes, tokens and Google responses out of logs and URLs. */}
    const landing=flow?.owner?settingsPath:result.startsWith('login-')?workspacePath:homePath;
    res.writeHead(303,{Location:landing+'?google='+result});res.end();
  }
  async function token(s){
    const row=db.prepare('SELECT refresh FROM drive_grants WHERE subject=?').get(s.subject);
    if(!row)throw fail(403,'请重新授权 Google Drive');
    const result=await exchange({grant_type:'refresh_token',refresh_token:unseal(row.refresh)});
    if(!result.access_token || !result.scope?.split(' ').includes(drive))throw fail(403,'未获得 Google Drive 权限');
    return {subject:s.subject,token:result.access_token,expires:Date.now()+Number(result.expires_in)*1000};
  }
  return {start,finish,granted,token,forget};
}
