// No user URL, redirect destination or result URL is ever fetched by this service.
// Only the fixed public search APIs below perform retrieval. No incoming headers are forwarded.
import { isIP } from 'node:net';

const fail=(status,message)=>Object.assign(new Error(message),{status});
const originUA='GoodnotebilityTutor/1.0 (https://github.com/duyufansh2008/Goodnotebility)';
const unavailable=()=>fail(503,'公开资料服务暂不可用');
const clean=(s,n)=>typeof s==='string'?Array.from(s.replace(/[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]/gu,' ').replace(/\s+/gu,' ').trim()).slice(0,n).join(''):'';
const languages=new Set(['en','zh-Hans','zh-Hant']);
export function publicLink(value){
  if(typeof value!=='string'||value.length>2048)return null;
  try{
    const u=new URL(value),h=u.hostname;
    if(u.protocol!=='https:'||u.port||u.username||u.password||isIP(h)||!/^(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,63}$/i.test(h)
       ||/(?:^|\.)(?:local|localhost|internal|intranet|lan|test|invalid|example|onion|home\.arpa|arpa)$/i.test(h))return null;
    u.hash='';return u.href;
  }catch{return null;}
}
function sources(rows){
  const seen=new Set(),answer=[];
  for(const row of rows){
    const url=publicLink(row?.url),title=clean(row?.title,140),excerpt=clean(row?.excerpt,520);
    if(!url||!title||!excerpt||seen.has(url))continue;
    seen.add(url);answer.push({url,title,excerpt});if(answer.length===3)break;
  }
  return answer;
}
async function readJSON(response,limit){
  if(!response.ok||!response.headers.get('content-type')?.toLowerCase().includes('application/json')||Number(response.headers.get('content-length'))>limit){
    await response.body?.cancel();throw unavailable();
  }
  if(!response.body)throw unavailable();
  const parts=[];let n=0;
  for await(const chunk of response.body){if((n+=chunk.length)>limit)throw unavailable();parts.push(chunk);}
  try{return JSON.parse(Buffer.concat(parts).toString('utf8'));}catch{throw unavailable();}
}
export async function research({query,language,paidKey='',request=fetch,signal}){
  const headers={'User-Agent':originUA,Accept:'application/json'};
  if(paidKey){
    // content contains retrieved text chunks, not an AI-generated answer. Do not request HTML or raw pages.
    const raw=await readJSON(await request('https://api.tavily.com/search',{method:'POST',redirect:'error',signal,
      headers:{...headers,'Content-Type':'application/json',Authorization:'Bearer '+paidKey},
      body:JSON.stringify({query,max_results:3,search_depth:'basic',include_answer:false,include_raw_content:false})}),196608);
    if(!Array.isArray(raw?.results))throw unavailable();
    return {scope:'web',sources:sources(raw.results.map(r=>({url:r?.url,title:r?.title,excerpt:r?.content})))};
  }
  const host=language==='en'?'en.wikipedia.org':'zh.wikipedia.org';
  const api=new URL('https://'+host+'/w/api.php');
  const params={action:'query',format:'json',formatversion:'2',generator:'search',gsrsearch:query,gsrnamespace:'0',gsrlimit:'3',
    prop:'extracts',exintro:'1',explaintext:'1',exchars:'550',exlimit:'3',...(language!=='en'&&{variant:language.toLowerCase()})};
  api.search=new URLSearchParams(params).toString();
  const raw=await readJSON(await request(api,{method:'GET',headers,redirect:'error',signal}),98304);
  if(raw?.error||!raw||typeof raw!=='object'||(!raw.query&&!Object.hasOwn(raw,'batchcomplete')))throw unavailable();
  const pages=raw.query?.pages??[];if(!Array.isArray(pages))throw unavailable();
  return {scope:'wikipedia',sources:sources([...pages].sort((a,b)=>a.index-b.index).filter(p=>Number.isSafeInteger(p.pageid)&&p.pageid>0)
    .map(p=>({url:'https://'+host+'/?curid='+p.pageid,title:p.title,excerpt:p.extract})))};
}
export function createResearchRoute({origin,session,paidKey=()=>'',enabled=()=>true,request=fetch,now=Date.now}){
  // Memory is bounded by the global hourly reservation. In this single-process service nginx replaces X-Real-IP.
  let active=0;const calls=[];
  return async function route(req,res){
    if(req.method!=='POST'){res.setHeader('Allow','POST');throw fail(405,'请使用 POST');}
    if(req.headers.origin!==origin)throw fail(403,'请从画布发起请求');
    if(req.headers['content-type']?.split(';')[0]!=='application/json')throw fail(415,'请求格式错误');
    if(!enabled())throw unavailable();
    const parts=[];let n=0;
    if(Number(req.headers['content-length'])>2048)throw fail(413,'查询过长');
    for await(const part of req){if((n+=part.length)>2048)throw fail(413,'查询过长');parts.push(part);}
    let data;try{data=JSON.parse(Buffer.concat(parts).toString('utf8'));}catch{throw fail(400,'查询格式错误');}
    if(!data||typeof data!=='object'||Object.keys(data).some(k=>!['query','language'].includes(k))||
       typeof data.query!=='string'||!languages.has(data.language)||!data.query.trim()||data.query.length>240||
       /[\u0000-\u001f\u007f]/u.test(data.query))throw fail(400,'查询格式错误');
    const user=session(req),ip=req.headers['x-real-ip']||req.socket.remoteAddress,t=now();
    while(calls.length&&calls[0].at<=t-3600000)calls.shift();
    if(active>=4||calls.length>=180||calls.filter(c=>c.at>t-60000&&(c.ip===ip||(user&&c.user===user.subject))).length>=4)
      throw fail(429,'提问过于频繁，请稍后再试');
    const stop=new AbortController(),close=()=>stop.abort();res.once('close',close);
    calls.push({at:t,ip,user:user?.subject});active++;
    try{
      const result=await research({query:data.query.trim(),language:data.language,paidKey:user?paidKey():'',request,
        signal:AbortSignal.any([stop.signal,AbortSignal.timeout(9000)])});
      res.end(JSON.stringify(result));
    }catch{throw unavailable();}finally{active--;res.off('close',close);}
  };
}
