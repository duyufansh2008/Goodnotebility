import {bins, edgesFor, comparableMetrics, devices, glassBackends, histogramSize, mergeMetrics, modes, paperBackends, percentile, variants} from '../src/render/report-shape.mjs';

const retention=30*86400;
const quota=60000;
const maxBytes=4096;
const fail=(status,message)=>Object.assign(Error(message),{status});
const known=(array,value)=>array.includes(value);
function validate(data) {
  if (!data || typeof data!=='object' || Array.isArray(data) ||
      typeof data.id!=='string' || !/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(data.id) ||
      typeof data.build!=='string' || !/^index-[A-Za-z0-9_-]{6,24}$/.test(data.build) ||
      ('powerSaving' in data && typeof data.powerSaving!=='boolean') ||
      !known(devices,data.device) || !known(modes,data.mode) || !known(variants,data.variant) ||
      !known(paperBackends,data.paper) || !known(glassBackends,data.glass) ||
      !known(glassBackends,data.atlas) || !known(glassBackends,data.controls) ||
      !data.metrics || typeof data.metrics!=='object' || Array.isArray(data.metrics)) {
    throw fail(422,'Invalid render performance report');
  }
  const metrics={};
  for (const [key,counts] of Object.entries(data.metrics)) {
    if (!Object.hasOwn(bins,key) || !Array.isArray(counts) ||
        counts.length!==(data.powerSaving===undefined ? edgesFor(key,counts) : bins[key]).length+1 || !counts.every(n=>Number.isInteger(n) && n>=0 && n<=10000) ||
        histogramSize(counts)>10000) throw fail(422,'Invalid metric histogram');
    if (histogramSize(counts)) metrics[key]=counts;
  }
  if (!Object.keys(metrics).length) throw fail(422,'No render metrics');
  return {...data,metrics};
}

export function openRenderPerformance(db,origin) {
  db.exec(`CREATE TABLE IF NOT EXISTS render_performance (
    id TEXT PRIMARY KEY, received INTEGER NOT NULL, device TEXT NOT NULL, mode TEXT NOT NULL,
    variant TEXT NOT NULL, build TEXT NOT NULL, paper TEXT NOT NULL,
    glass TEXT NOT NULL, atlas TEXT NOT NULL, controls TEXT NOT NULL, metrics TEXT NOT NULL
  );
  CREATE INDEX IF NOT EXISTS render_performance_received ON render_performance(received);`);
  const insert=db.prepare(`INSERT OR IGNORE INTO render_performance VALUES (?,?,?,?,?,?,?,?,?,?,?)`);
  const prune=db.prepare('DELETE FROM render_performance WHERE received<?');
  const count=db.prepare('SELECT count(*) AS total FROM render_performance');
  const rows=db.prepare(`SELECT device,mode,variant,build,paper,glass,atlas,controls,metrics
    FROM render_performance WHERE device=? AND received>=? ORDER BY received DESC`);
  let nextCleanup=0, accepted=0;
  const limits=new Map();
  function maintain(now) {
    if (now<nextCleanup) return;
    prune.run(now-retention);
    accepted=count.get().total;
    nextCleanup=now+300;
    for (const [subject,limit] of limits) if (now-limit.at>=60) limits.delete(subject);
  }
  function admit(subject,now) {
    let limit=limits.get(subject);
    if (!limit || now-limit.at>=60) {
      if (limits.size>=4096 && !limit) limits.delete(limits.keys().next().value);
      limit={at:now,count:0};limits.set(subject,limit);
    }
    if (++limit.count>24 || accepted>=quota) throw fail(429,'Render reporting is busy');
  }

  maintain(Math.floor(Date.now()/1000));
  const timer=setInterval(()=>maintain(Math.floor(Date.now()/1000)),300000);
  timer.unref();
  const handle=async (req,res,url,requireSession)=>{
    const now=Math.floor(Date.now()/1000);
    maintain(now);
    res.setHeader('Cache-Control','no-store');
    res.setHeader('Content-Type','application/json; charset=utf-8');
    const session=requireSession(req);
    if (req.method==='GET') {
      if (session.role!=='admin') throw fail(403,'Administrator required');
      const device=url.searchParams.get('device') ?? 'ipad';
      if (!known(devices,device)) throw fail(400,'Invalid device');
      const groups=new Map();
      for (const {metrics,...dimensions} of rows.iterate(device,now-retention)) {
        // Keep the existing database and queued pre-upgrade reports readable.
        const [mode,power]=dimensions.mode.split('/');
        dimensions.mode=mode;
        if(power)dimensions.powerSaving=power==='saving';
        const histogram=JSON.parse(metrics);
        // An old cached client can still flush a legacy 21-bin FPS batch.
        const legacy=Object.entries(histogram).some(([metric,values])=>metric.endsWith('Fps') && values.length!==bins[metric].length+1);
        const key=JSON.stringify([dimensions,legacy]);
        let group=groups.get(key);
        if (!group) {
          if (groups.size>=300) continue;
          group={...dimensions,batches:0,metrics:{}};groups.set(key,group);
        }
        group.batches++;
        mergeMetrics(group.metrics,comparableMetrics(dimensions.build,histogram));
      }
      return res.end(JSON.stringify({device,days:30,groups:[...groups.values()].map(({metrics,...group})=>({
        ...group,metrics:Object.fromEntries(Object.entries(metrics).map(([key,values])=>[key,{
          count:histogramSize(values),p50:percentile(values,key,.5),p95:percentile(values,key,.95),
          p99:percentile(values,key,.99),histogram:values
        }]))
      }))}));
    }
    if (req.method!=='POST') {
      res.setHeader('Allow','GET, POST');throw fail(405,'Method not allowed');
    }
    if (req.headers.origin!==origin) throw fail(403,'Invalid origin');
    if (req.headers['content-type']?.split(';')[0]!=='application/json') throw fail(415,'JSON required');
    if (Number(req.headers['content-length'])>maxBytes) throw fail(413,'Report too large');
    admit(session.subject??session.role,now);
    const parts=[];
    let size=0;
    for await (const part of req) {
      if ((size+=part.length)>maxBytes) throw fail(413,'Report too large');
      parts.push(part);
    }
    let data;
    try {data=JSON.parse(Buffer.concat(parts).toString());} catch {throw fail(400,'Invalid JSON');}
    const r=validate(data);
    const mode=r.powerSaving===undefined?r.mode:r.mode+(r.powerSaving?'/saving':'/standard');
    accepted+=Number(insert.run(r.id,now,r.device,mode,r.variant,r.build,r.paper,r.glass,r.atlas,r.controls,JSON.stringify(r.metrics)).changes);
    res.writeHead(204,{'Cache-Control':'no-store'}).end();
  };
  return {handle,close:()=>clearInterval(timer)};
}
