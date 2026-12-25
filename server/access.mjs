import {openDiagnostics} from "./ios-diagnostics.mjs";
import {openRenderPerformance} from './render-performance.mjs';
import {reportPath} from '../shared/report-shape.mjs';
import {openAppleIdentity} from './apple-identity.mjs';
import {googleAuth} from './google.mjs';
import { DatabaseSync } from 'node:sqlite';
import { createHash, createPrivateKey, randomBytes, scrypt, sign, timingSafeEqual } from 'node:crypto';
import { promisify } from 'node:util';
import {journalLayout} from '../shared/journal-layout.ts';
import {releaseNotes,newestRelease} from '../shared/releases.ts';
import { validateBackup } from '../src/ink/ink.ts';

const derive=promisify(scrypt);
const fail=(status,message)=>Object.assign(new Error(message),{status});
// Invitation-era cookies have no account identity and must go through login again.
const sessionDigest=token=>createHash('sha256').update('account:'+token).digest('hex');
const sessionToken=req=>/(?:^|;\s*)write_session=([a-f0-9]{64})(?:;|$)/.exec(req.headers.cookie || '')?.[1];
const lifetime=7*24*60*60*1000;
async function body(req,limit){
  if(!/^application\/json(?:;|$)/i.test(req.headers['content-type'] || ''))throw fail(415,'需要 JSON 请求');
  const chunks=[];let size=0;
  for await(const chunk of req){size+=chunk.length;if(size>limit)throw fail(413,'内容过大');chunks.push(chunk);}
  try{return JSON.parse(Buffer.concat(chunks).toString('utf8'));}catch{throw fail(400,'请求格式无效');}
}
export function openAccess({filename,credentials,origin,google,googleRequest,apple,appleRequest}){
  const privateKey=createPrivateKey({key:credentials.key,format:'jwk'});
  const admin=credentials.admin;
  const googleAdminEmail=credentials.googleAdminEmail?.trim().toLowerCase();
  if(credentials.googleAdminEmail!==undefined && !/^[^\s@]+@[^\s@]+$/.test(googleAdminEmail || ''))
    throw Error('无效的 Google 管理员邮箱');
  if(!admin?.username || !/^[a-f0-9]{40}$/.test(admin.salt) || !/^[a-f0-9]{64}$/.test(admin.hash))throw Error('无效的管理员凭据');
  const db=new DatabaseSync(filename);
  db.exec(`PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON;
    CREATE TABLE IF NOT EXISTS sessions (token TEXT PRIMARY KEY,role TEXT NOT NULL,expires INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS google_identities (token TEXT PRIMARY KEY REFERENCES sessions(token) ON DELETE CASCADE, subject TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS journal (id TEXT PRIMARY KEY,value TEXT,rev INTEGER NOT NULL,edited INTEGER NOT NULL);
    CREATE INDEX IF NOT EXISTS journal_rev ON journal(rev);`);
  const renderPerformance=openRenderPerformance(db,origin);
  const diagnostics=openDiagnostics(db);
  const appleIdentity=openAppleIdentity(db,apple,appleRequest);
  const revision=db.prepare('SELECT coalesce(max(rev),0) AS rev FROM journal');
  const seed=db.prepare('INSERT OR IGNORE INTO journal VALUES(?,?,?,0)');
  db.exec('BEGIN IMMEDIATE');
  try{
    const rev=revision.get().rev+1;
    db.exec('CREATE TABLE IF NOT EXISTS journal_layout (id INTEGER PRIMARY KEY, newest TEXT NOT NULL)');
    if(db.prepare('SELECT newest FROM journal_layout WHERE id=1').get()?.newest!==newestRelease){
      const rows=db.prepare('SELECT value,edited FROM journal WHERE value IS NOT NULL').all();
      const items=rows.map(row=>JSON.parse(row.value));
      const relocate=journalLayout(items);
      const update=db.prepare('UPDATE journal SET value=?,rev=? WHERE id=?');
      const date=releaseNotes()[1];
      for(const [i,item] of items.entries()){
        const next=item.id===date.id && !rows[i].edited?date:relocate(item);
        if(next!==item)update.run(JSON.stringify(next),rev,item.id);
      }
      db.prepare('INSERT OR REPLACE INTO journal_layout VALUES(1,?)').run(newestRelease);
    }
    for(const item of releaseNotes())seed.run(item.id,JSON.stringify(item),rev);
    db.exec('COMMIT');
  }catch(err){db.exec('ROLLBACK');throw err;}
  const changes=db.prepare('SELECT id,value,rev FROM journal WHERE rev>? ORDER BY rev,id');
  const write=db.prepare('INSERT OR REPLACE INTO journal VALUES(?,?,?,1)');
  const existing=db.prepare('SELECT value,rev,edited FROM journal WHERE id=?');
  const failures=new Map();let activeLogins=0;
  const cookie='; Path=/write/; HttpOnly; SameSite=Lax'+(origin.startsWith('https:')?'; Secure':'');
  function session(req){
    const token=sessionToken(req);
    if(!token)return;
    const s=db.prepare("SELECT token AS id,role,expires,coalesce(subject,'admin') AS subject FROM sessions LEFT JOIN google_identities USING(token) WHERE token=? AND expires>? AND (role='admin' OR subject IS NOT NULL)").get(sessionDigest(token),Date.now());
    if(s?.subject==='admin' && googleAdminEmail)s.role='user';
    return s;
  }
  function describe(s){
    if(!s)return {role:null};
    // An offline receipt can unlock this device's personal boards only.
    const subject=s.subject || 'admin';
    const proof=sign(null,Buffer.from('google-personal:'+subject+':'+s.expires),privateKey).toString('base64');
    return {role:s.role,subject,expires:s.expires,proof,drive:auth?.granted(s) || false,...(auth?.notesGranted(s) && {notability:true})};
  }
  function issue(req,res,role,subject,clear){
    const token=randomBytes(32).toString('hex'),id=sessionDigest(token),expires=Date.now()+lifetime;
    const previous=sessionToken(req);
    db.prepare('DELETE FROM sessions WHERE expires<=?').run(Date.now());
    if(previous){db.prepare('DELETE FROM sessions WHERE token=?').run(sessionDigest(previous));}
    db.prepare('INSERT INTO sessions VALUES(?,?,?)').run(id,role,expires);
    if(subject!=='admin')db.prepare('INSERT INTO google_identities VALUES(?,?)').run(id,subject);
    const header='write_session='+token+'; Max-Age='+Math.floor(lifetime/1000)+cookie;
    res.setHeader('Set-Cookie',clear?[clear,header]:header);
    return {id,role:subject==='admin' && googleAdminEmail?'user':role,subject,expires};
  }
  const auth=google && googleAuth({db,web:google,origin,session,issue,adminEmail:googleAdminEmail,request:googleRequest});
  function requireSession(req){
    const s=session(req);if(!s)throw fail(401,'请先登录');return s;
  }
  async function route(req,res){
    const url=new URL(req.url,origin),path=url.pathname;
    if(path===reportPath)return renderPerformance.handle(req,res,url,requireSession);
    if(req.method!=='GET' && req.headers.origin!==origin)throw fail(403,'请从画布发起请求');
    const reply=value=>res.end(JSON.stringify(value));
    if(path.startsWith('/write/api/auth/apple/native/')){
      const action=path.slice('/write/api/auth/apple/native/'.length);
      if(action==='capability' && req.method==='GET')return reply({available:!!appleIdentity});
      if(!appleIdentity)throw fail(503,'Apple 登录暂不可用。');
      if(req.method!=='POST')throw fail(405,'请求方法无效');
      if(action==='challenge')return reply(appleIdentity.challenge(await body(req,1024),req.headers['x-real-ip'] || req.socket.remoteAddress));
      if(action==='status' || action==='logout')return reply(appleIdentity.receipt(await body(req,1024),action==='logout'));
      if(action==='complete')return reply(await appleIdentity.complete(await body(req,24*1024)));
      throw fail(404,'找不到接口');
    }
    if(path==="/write/api/ios/diagnostics"){
      const receipt=await diagnostics.submit(req,body);
      res.statusCode=201;
      return reply(receipt);
    }
    if(path==='/write/api/auth/google/callback' && req.method==='GET' && auth)return auth.finish(req,res,url);
    if(path==='/write/api/auth/google/ios' && req.method==='GET' && auth)return auth.beginNative(req,res,url);
    if(path==='/write/api/auth/google/ios' && req.method==='POST' && auth)
      return reply(describe(auth.completeNative(req,res,await body(req,1024))));
    if(path==='/write/api/account/delete' && auth){
      if(req.method!=='POST')throw fail(405,'请求方法无效');
      // Native proof is self-contained and bound to the verified subject.
      // Cookie output is intentionally omitted: the client clears its own session.
      return reply(await auth.completeDelete(req,res,await body(req,1024)));
    }
    if(path==='/write/api/auth/google/start' && req.method==='POST' && auth){
      const data=await body(req,1024);return reply(await auth.start(req,res,data.mode,data.subject));
    }
    const notes=path==='/write/api/notability-token';
    if((notes || path==='/write/api/drive-token') && auth){
      const s=requireSession(req);
      if(s.subject==='admin' || s.subject!==req.headers['x-write-subject'])throw fail(403,'Google 账户已经切换');
      if(req.method==='DELETE'){auth.forget(s.subject,notes);return reply({ok:true});}
      if(req.method!=='POST')throw fail(405,'请求方法无效');
      return reply(await auth.token(req,s,notes));
    }
    if(path==='/write/api/session' || path==='/write/api/admin-session'){

      if(req.method==='GET')return reply(describe(session(req)));
      if(req.method==='DELETE'){
        const token=sessionToken(req);
        if(token){db.prepare('DELETE FROM sessions WHERE token=?').run(sessionDigest(token));}
        res.setHeader('Set-Cookie','write_session=; Max-Age=0'+cookie);return reply({role:null});
      }
      if(req.method!=='POST')throw fail(405,'请求方法无效');
      if(path!=='/write/api/admin-session')throw fail(405,'请使用 Google 账户登录');
      const {username,password}=await body(req,4096) || {};
      if(typeof username!=='string' || !username.length || username.length>128 ||
        typeof password!=='string' || !password.length || password.length>128)throw fail(400,'请输入帐号和密码');
      const ip=req.headers['x-real-ip'] || req.socket.remoteAddress,now=Date.now();
      for(const [id,entry] of failures)if(entry.until<=now)failures.delete(id);
      const entry=failures.get(ip) || {count:0,until:now+60000};
      if(entry.count>=8 || activeLogins>=4 || failures.size>4096)throw fail(429,'尝试次数过多，请稍后再试');
      entry.count++;failures.set(ip,entry);activeLogins++;
      let bytes;try{bytes=await derive(password,admin.salt,32);}finally{activeLogins--;}
      if(!timingSafeEqual(bytes,Buffer.from(admin.hash,'hex')) || username!==admin.username)throw fail(401,'帐号或密码不正确');
      failures.delete(ip);
      return reply(describe(issue(req,res,'admin','admin')));
    }
    const s=requireSession(req);
    if(path!=='/write/api/journal')throw fail(404,'找不到接口');
    if(req.method==='GET'){
      const since=Number(url.searchParams.get('since') || 0);
      if(!Number.isSafeInteger(since) || since<0)throw fail(400,'版本无效');
      const rev=revision.get().rev;
      return reply({rev,changes:changes.all(since).map(r=>[r.id,r.value===null?null:JSON.parse(r.value),r.rev])});
    }
    if(req.method!=='PATCH')throw fail(405,'请求方法无效');
    if(s.role!=='admin')throw fail(403,'只有管理员可以编辑更新日志');
    const payload=await body(req,160*1024*1024),batch=payload?.changes;
    if(!Array.isArray(batch) || !batch.length || batch.length>100000)throw fail(400,'更改数量无效');
    const ids=new Set();
    try{
      for(const row of batch){
        if(!Array.isArray(row) || row.length!==3)throw Error();
        const [id,item,base]=row;
        if(typeof id!=='string' || !/^[\w-]{1,96}$/.test(id) || ids.has(id) ||
          (item!==null && item?.id!==id) || !Number.isSafeInteger(base) || base<0)throw Error();
        ids.add(id);
      }
      validateBackup({format:'miles-write',version:4,strokes:batch.map(r=>r[1]).filter(i=>i!==null)});
    }catch{throw fail(400,'画布对象无效');}
    db.exec('BEGIN IMMEDIATE');
    try{
      const rev=revision.get().rev+1,versions=[];
      for(const [id,item,base] of batch){
        const row=existing.get(id),value=item===null?null:JSON.stringify(item);
        if(row && ((payload.legacy===true && row.edited) || row.value===value)){versions.push([id,row.rev]);continue;}
        if(payload.legacy!==true && (row?.rev || 0)!==base)throw fail(409,'此处已在另一设备修改，请导出本地更改后重新打开');
        write.run(id,value,rev);versions.push([id,rev]);
      }
      db.exec('COMMIT');return reply({versions});
    }catch(err){db.exec('ROLLBACK');throw err;}
  }
  return {route,session,requireSession,close:()=>{auth?.close();diagnostics.close();renderPerformance.close();db.close();}};
}
