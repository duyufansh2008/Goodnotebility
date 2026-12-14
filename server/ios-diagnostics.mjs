import {randomUUID} from 'node:crypto';

const fail=(status,message)=>Object.assign(new Error(message),{status});
const events=new Set(['launch','writing','zoom','object','memoryWarning','saveFailed']);
const keys=(x,allowed)=>x && typeof x==='object' && !Array.isArray(x) && Object.keys(x).every(k=>allowed.includes(k));
const number=(n,min,max)=>Number.isSafeInteger(n) && n>=min && n<=max;
const array=(a,max,valid)=>Array.isArray(a) && a.length<=max && a.every(valid);
const version=x=>typeof x==='string' && /^\d{1,4}(?:\.\d{1,5}){1,2}$/.test(x);
const uuid=x=>typeof x==='string' && /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(x);
const bounded=n=>number(n,0,1e12);
const micros=n=>number(n,0,3_600_000_000);
const period=n=>number(n,0,4_102_444_800);
const diagnosticVersion=x=>x===undefined || typeof x==='string' && x.length<=24 && /^\d{1,10}(?:\.\d{1,5}){0,2}$/.test(x);
const crash=(c,extended)=>keys(c,extended?['signal','exception','binary','offsets','version','period','occurrence']:
  ['signal','exception','binary','offsets']) && number(c.signal,-1,255) &&
  number(c.exception,-1,65535) && (c.binary===undefined || uuid(c.binary)) &&
  array(c.offsets,24,n=>number(n,0,0xffffffff)) && diagnosticVersion(c.version) &&
  (c.period===undefined || period(c.period)) && (c.occurrence===undefined || bounded(c.occurrence));

const totals=t=>keys(t,['count','totalMicros','peakMicros','over50ms']) &&
  bounded(t.count) && number(t.totalMicros,0,Number.MAX_SAFE_INTEGER) &&
  micros(t.peakMicros) && number(t.over50ms,0,t.count);
const checkpoint=t=>keys(t,['build','updatedFrames','metal','frames','callbacks','inputs']) &&
  number(t.build,0,999999999) && bounded(t.updatedFrames) && bounded(t.metal) &&
  [t.frames,t.callbacks,t.inputs].every(totals);
const series=['frames','callbacks','inputs','writing','pan','zoom','hover'];
const summary=t=>keys(t,['count','p95','p99']) && number(t.count,0,1200) &&
  micros(t.p95) && micros(t.p99) && t.p95<=t.p99;
const samples=t=>keys(t,['current','previous','preferredHz',...series]) && checkpoint(t.current) &&
  (t.previous===undefined || checkpoint(t.previous)) && number(t.preferredHz,0,480) && series.every(k=>summary(t[k]));
const incident=i=>keys(i,['period','hangs','longestHangMS','cpu','disk']) && period(i.period) &&
  number(i.longestHangMS,0,86_400_000) && [i.hangs,i.cpu,i.disk].every(bounded);
const exitCounts=['abnormal','badAccess','watchdog','memoryLimit','backgroundWatchdog','backgroundMemoryLimit','backgroundPressure'];
const exits=e=>keys(e,['period','version','mixedVersions',...exitCounts]) && period(e.period) && diagnosticVersion(e.version) &&
  typeof e.mixedVersions==='boolean' && exitCounts.every(k=>bounded(e[k]));

// No free-form text, raw system logs, addresses, account identifiers or attachments.
function valid(x) {
  const extended=x?.schema===2;
  const allowed=['schema','version','system','build','device','memoryMB','thermal','lowPower','metal',
    'refreshHz','zoom','events','frameMicros','crashes'];
  if(extended)allowed.push('samples','incidents','exits');
  return keys(x,allowed) && (extended || x.schema===1) && version(x.version) && version(x.system) &&
    number(x.build,0,999999999) && ['iPad','iPhone'].includes(x.device) &&
    number(x.memoryMB,0,131072) && number(x.thermal,0,3) &&
    typeof x.lowPower==='boolean' && typeof x.metal==='boolean' && number(x.refreshHz,0,480) &&
    number(x.zoom,1,800) && array(x.events,32,event=>events.has(event)) &&
    array(x.frameMicros,60,n=>number(n,0,10000000)) && array(x.crashes,extended?16:3,c=>crash(c,extended)) &&
    (!extended || samples(x.samples) && array(x.incidents,8,incident) && (x.exits===undefined || exits(x.exits)));
}

export function openDiagnostics(db) {
  db.exec('CREATE TABLE IF NOT EXISTS ios_diagnostics (id TEXT PRIMARY KEY, received INTEGER NOT NULL, report TEXT NOT NULL); CREATE INDEX IF NOT EXISTS ios_received ON ios_diagnostics(received)');
  const insert=db.prepare('INSERT INTO ios_diagnostics VALUES(?,?,?)');
  const count=db.prepare('SELECT count(*) AS n FROM ios_diagnostics WHERE received>=?');
  const remove=db.prepare('DELETE FROM ios_diagnostics WHERE received<=?');
  const cleanup=()=>remove.run(Date.now()-14*86400000);
  cleanup();
  const sweep=setInterval(cleanup,3600000).unref();
  // The loopback listener only trusts the address set by the reverse proxy.
  // Limit anonymous submissions without persisting this key in the database.
  const rates=new Map();
  let resetAt=0;
  return {
    close:()=>clearInterval(sweep),
    async submit(req,readBody) {
      if(req.method!=='POST')throw fail(405,'POST only');
      const now=Date.now();
      if(now>=resetAt){resetAt=now+60000;rates.clear();}
      const address=req.headers['x-real-ip'] || req.socket.remoteAddress;
      const hits=(rates.get(address) || 0)+1;
      if(hits>12 || rates.size>=2000)throw fail(429,'Please try again later');
      rates.set(address,hits);
      if(Number(req.headers['content-length'])>16384)throw fail(413,'Report too large');
      const report=await readBody(req,16384);
      if(report?.schema!==2 && (Number(req.headers['content-length'])>8192 || Buffer.byteLength(JSON.stringify(report))>8192))
        throw fail(413,'Report too large');
      if(!valid(report))throw fail(422,'Invalid diagnostic report');
      if(count.get(now-86400000).n>=2000)throw fail(429,'Please try again later');
      const id=randomUUID();
      insert.run(id,now,JSON.stringify(report));
      return {id};
    }
  };
}
