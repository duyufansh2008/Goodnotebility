import { DatabaseSync } from 'node:sqlite';
import { createHash, createPrivateKey, randomBytes, scrypt, sign, timingSafeEqual } from 'node:crypto';
import { promisify } from 'node:util';
import { releaseNotes } from '../src/releases.ts';
import { validateBackup } from '../src/ink.ts';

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
export function openAccess({filename,credentials,origin}){
  const privateKey=createPrivateKey({key:credentials.key,format:'jwk'});
  const accounts=new Map(['user','admin'].map(role=>{
    const {username,salt,hash}=credentials[role];
    if(typeof username!=='string' || !username || username.length>128 ||
      !/^[a-f0-9]{40}$/.test(salt) || !/^[a-f0-9]{64}$/.test(hash))throw Error('无效的帐号凭据');
    return [username,{role,salt,hash:Buffer.from(hash,'hex')}];
  }));
  if(accounts.size!==2)throw Error('无效的帐号凭据');
  const fallback=accounts.get(credentials.user.username);
  const db=new DatabaseSync(filename);
  db.exec(`PRAGMA journal_mode=WAL;
    CREATE TABLE IF NOT EXISTS sessions (token TEXT PRIMARY KEY,role TEXT NOT NULL,expires INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS journal (id TEXT PRIMARY KEY,value TEXT,rev INTEGER NOT NULL,edited INTEGER NOT NULL);
    CREATE INDEX IF NOT EXISTS journal_rev ON journal(rev);`);
  const revision=db.prepare('SELECT coalesce(max(rev),0) AS rev FROM journal');
  const seed=db.prepare('INSERT OR IGNORE INTO journal VALUES(?,?,?,0)');
  db.exec('BEGIN IMMEDIATE');
  try{
    const rev=revision.get().rev+1;
    for(const item of releaseNotes())seed.run(item.id,JSON.stringify(item),rev);
    db.exec('COMMIT');
  }catch(err){db.exec('ROLLBACK');throw err;}
  const changes=db.prepare('SELECT id,value,rev FROM journal WHERE rev>? ORDER BY rev,id');
  const write=db.prepare('INSERT OR REPLACE INTO journal VALUES(?,?,?,1)');
  const existing=db.prepare('SELECT value,rev,edited FROM journal WHERE id=?');
  const failures=new Map();let activeLogins=0;
  const cookie='; Path=/write/; HttpOnly; SameSite=Strict'+(origin.startsWith('https:')?'; Secure':'');
  function session(req){
    const token=sessionToken(req);
    if(token)return db.prepare('SELECT role,expires FROM sessions WHERE token=? AND expires>?').get(sessionDigest(token),Date.now());
  }
  function describe(s){
    if(!s)return {role:null};
    // An offline receipt can unlock this device's personal boards only.
    const proof=sign(null,Buffer.from('account-personal:'+s.expires),privateKey).toString('base64');
    return {...s,proof};
  }
  function requireSession(req){
    const s=session(req);if(!s)throw fail(401,'请先登录');return s;
  }
  async function route(req,res){
    const url=new URL(req.url,origin),path=url.pathname;
    if(req.method!=='GET' && req.headers.origin!==origin)throw fail(403,'请从画布发起请求');
    const reply=value=>res.end(JSON.stringify(value));
    if(path==='/write/api/session'){
      if(req.method==='GET')return reply(describe(session(req)));
      if(req.method==='DELETE'){
        const token=sessionToken(req);
        if(token)db.prepare('DELETE FROM sessions WHERE token=?').run(sessionDigest(token));
        res.setHeader('Set-Cookie','write_session=; Max-Age=0'+cookie);return reply({role:null});
      }
      if(req.method!=='POST')throw fail(405,'请求方法无效');
      const {username,password}=await body(req,4096) || {};
      if(typeof username!=='string' || !username.length || username.length>128 ||
        typeof password!=='string' || !password.length || password.length>128)throw fail(400,'请输入帐号和密码');
      const ip=req.headers['x-real-ip'] || req.socket.remoteAddress,now=Date.now();
      for(const [id,entry] of failures)if(entry.until<=now)failures.delete(id);
      const entry=failures.get(ip) || {count:0,until:now+60000};
      if(entry.count>=8 || activeLogins>=4 || failures.size>4096)throw fail(429,'尝试次数过多，请稍后再试');
      entry.count++;failures.set(ip,entry);activeLogins++;
      const account=accounts.get(username),verifier=account || fallback;
      let bytes;try{bytes=await derive(password,verifier.salt,32);}finally{activeLogins--;}
      if(!timingSafeEqual(bytes,verifier.hash) || !account)throw fail(401,'帐号或密码不正确');
      failures.delete(ip);
      const {role}=account,expires=now+lifetime,token=randomBytes(32).toString('hex');
      const previous=sessionToken(req);
      db.prepare('DELETE FROM sessions WHERE expires<=?').run(now);
      db.prepare('INSERT INTO sessions VALUES(?,?,?)').run(sessionDigest(token),role,expires);
      if(previous)db.prepare('DELETE FROM sessions WHERE token=?').run(sessionDigest(previous));
      res.setHeader('Set-Cookie','write_session='+token+'; Max-Age='+Math.floor(lifetime/1000)+cookie);
      return reply(describe({role,expires}));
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
  return {route,requireSession,close:()=>db.close()};
}
