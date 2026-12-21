import {nativeTools,nativeModes} from './native-tutor.mjs';
import {requestLanguage,translateFrom} from '../shared/language.ts';
import assistantMessages from '../shared/assistant-messages.ts';
import {confirmedNativeRecipient,streamChatKit} from './chatkit-proxy.mjs';
import {appleConfiguration} from './apple-identity.mjs';
import {createResearchRoute} from './tutor-web.mjs';
import { openAccess } from './access.mjs';
import {localizedTutorTools,tutorPrompt} from './tutor-prompts.mjs';
import {tools,boardContext} from './canvas-tools.mjs';
import {randomUUID} from 'node:crypto';
import { createServer } from 'node:http';
import { readFileSync } from 'node:fs';

const nameKey=readFileSync(process.env.CREDENTIALS_DIRECTORY+'/name-key','utf8').trim();
const origin=process.env.WRITE_ORIGIN || 'https://miles.bar';
const access=openAccess({filename:process.env.STATE_DIRECTORY+'/journal.sqlite',origin,apple:appleConfiguration(),
  google:JSON.parse(readFileSync(process.env.CREDENTIALS_DIRECTORY+'/google-oauth','utf8')).web,
  credentials:JSON.parse(readFileSync(process.env.CREDENTIALS_DIRECTORY+'/accounts','utf8'))});
const webSearch=createResearchRoute({origin,session:access.session,enabled:()=>process.env.WRITE_TUTOR_WEB_DISABLED!=='1',paidKey:()=>process.env.TUTOR_TAVILY_KEY?.trim()});
const limit=5*1024*1024;
const calls=[];
let active=0;
const fail=(status,message)=>Object.assign(new Error(message),{status});
function readImage(value) {
  if(typeof value!=='string' || !value.startsWith('data:image/jpeg;base64,'))return false;
  const encoded=value.slice(23);
  if(!encoded.length || encoded.length%4 || /[^A-Za-z0-9+/=]/.test(encoded))return false;
  const jpeg=Buffer.from(encoded,'base64');
  if(jpeg.length<16 || jpeg.readUInt16BE(0)!==0xffd8 || jpeg.readUInt16BE(jpeg.length-2)!==0xffd9)return false;
  for(let i=2;i+9<jpeg.length && jpeg[i]===255;){
    const type=jpeg[i+1],len=jpeg.readUInt16BE(i+2);
    if(len<2 || i+2+len>jpeg.length || type===0xda)return false;
    if([0xc0,0xc1,0xc2].includes(type)){
      const h=jpeg.readUInt16BE(i+5),w=jpeg.readUInt16BE(i+7);
      return len>=8 && h>0 && w>0 && h<=2048 && w<=2048;
    }
    i+=2+len;
  }
  return false;
}
async function handle(req,res){
  if(req.url==='/write/api/tutor/web')return webSearch(req,res);
  if(req.url==='/write/api/ios/ai-recipient' && req.method==='GET'){
    if(!await confirmedNativeRecipient())throw fail(503,'无法核实 AI 接收方');
    res.end(JSON.stringify({recipient:'to-tokens-v1'}));return;
  }
  const adminRoute=req.url==='/write/api/admin/ask' || req.url==='/write/api/admin/name';
  const naming=req.url==='/write/api/name' || req.url==='/write/api/admin/name';
  if(!adminRoute && !naming && req.url!=='/write/api/ask')return access.route(req,res);
  const session=access.requireSession(req);
  if(adminRoute){
    if(session.role!=='admin' || session.subject!==req.headers['x-write-subject'])
      throw fail(403,'请使用当前管理员账号登录');
    res.setHeader('X-Accel-Buffering','no');
  }
  if(req.method!=='POST'){res.setHeader('Allow','POST');throw fail(405,'请使用 POST');}
  if(req.headers.origin!==origin)throw fail(403,'请从画布发起请求');
  if(req.headers['content-type']?.split(';')[0]!=='application/json')throw fail(415,'请求格式错误');
  if(Number(req.headers['content-length'])>limit)throw fail(413,'画面太大，请缩小窗口再试');
  const parts=[];let size=0;
  for await(const part of req){if((size+=part.length)>limit)throw fail(413,'画面太大');parts.push(part);}
  let data;
  try{data=JSON.parse(Buffer.concat(parts).toString('utf8'));}catch{throw fail(400,'无法读取请求');}
  const language=requestLanguage(data?.language,req.headers['accept-language']);
  const local=source=>translateFrom(assistantMessages,language,source);
  const prompt=key=>tutorPrompt(key,language);
  const pages=data?.pages ?? [];
  if(!Array.isArray(pages) || (naming && pages.length>2) || !pages.every(readImage))throw fail(400,'附件预览无效');
  const recording = data?.recordingSummary === true;
  if(recording && (!adminRoute || naming || data.protocol !== 'chatkit' ||
      data.image !== undefined || pages.length || data.board !== undefined ||
      data.canvasActions !== false || data.history?.length !== 0 ||
      typeof data.study !== 'string' || !data.study.trim()))throw fail(400,'画面或提问格式错误');
  const textOnly=!naming && !recording && data?.textOnly===true && data.protocol==='chatkit' &&
    data.image===undefined && !pages.length && data.board===undefined && typeof data.question==='string' && !!data.question.trim();
  const omitCapture=adminRoute && !naming && !recording && data?.omitCapture===true && data.protocol==='chatkit' &&
    data.image===undefined && (pages.length>0 || data.board!==undefined) && typeof data.question==='string' && !!data.question.trim();
  if(data?.omitCapture===true && !omitCapture)throw fail(400,'无效的画面设置');
  if(data?.textOnly===true && !textOnly)throw fail(400,'纯文字提问格式错误');
  if(naming){
    if(typeof data?.context!=='string' || data.context.length>2400 || (!pages.length && !data.context.trim()))
      throw fail(400,'缺少命名所需的内容');
  }else if(!data || typeof data.question!=='string' || data.question.length>2000 || (!recording && !textOnly && !omitCapture && !readImage(data.image)) ||
    !Array.isArray(data.history) || data.history.length>6 || data.history.some((m,i)=>
      !m || m.role!==(i%2?'assistant':'user') || typeof m.content!=='string' || m.content.length>(i%2?6000:2000)) || data.history.length%2)
    throw fail(400,'画面或提问格式错误');
  const web=data.webEvidence===true;
  if(web&&(!adminRoute||!textOnly||data.canvasActions!==false||data.history.length||!data.study||
     Object.keys(data).some(k=>!['webEvidence','canvasActions','study','protocol','threadId','textOnly','language','question','history','pages'].includes(k))))
    throw fail(400,'公开资料请求格式错误');
  const study=data.study;
  if(study!==undefined && (!adminRoute || naming || data.protocol!=='chatkit' ||
      typeof study!=='string' || study.length>6000))throw fail(400,'画面或提问格式错误');
  const board=data.board && !naming && data.canvasActions===true && data.protocol==='chatkit' && data.question.trim()
    ?boardContext(data.board,readImage,adminRoute?pages.length:0):undefined;
  if(data.board!==undefined && !board)throw fail(400,'画面或提问格式错误');
  const now=Date.now(),ip=req.headers['x-real-ip'] || req.socket.remoteAddress;
  while(calls.length && calls[0].at<=now-3600000)calls.shift();
  // Reserve two concurrent slots and at least half the hourly budget for direct questions.
  if((naming && (active>=2 || calls.filter(c=>c.naming).length>=90)) || active>=4 || calls.length>=180 || calls.filter(c=>c.ip===ip && c.naming===naming && c.at>now-60000).length>=6)
    throw fail(429,'提问较多，请稍后再试');
  calls.push({ip,naming,at:now});active++;
  const cancel=new AbortController();
  res.on('close',()=>cancel.abort());
  const signal=AbortSignal.any([cancel.signal,AbortSignal.timeout(85000)]);
  const stream=!naming && !!req.headers.accept?.includes('text/event-stream');
  const actions=stream && data.canvasActions===true;
  const content=urls=>urls.map(url=>({type:'image_url',image_url:{url}}));
  try{
    if(!naming){
      const native=stream && data.protocol==='chatkit';
      if(native && (typeof data.threadId!=='string' || !/^[a-f0-9-]{36}$/i.test(data.threadId)))throw fail(400,'无效的对话记录');
      const context=native && actions?board:undefined;
      const question=data.question.trim() || local('解释这张画布');
      const v2=adminRoute && native && actions && !recording && data.nativeTutor===2;
      const responding=v2 && data.answerFromReads===true;
      const intent=['graph','plan','auto','explain'].includes(data.intent)?data.intent:'auto';
      let available=context?.available ?? (actions?tools:[]);
      const parts = web ? ['permitted','publicEvidence','language']
        : recording ? ['permitted','recording','noCue','metadataLanguage']
        : [textOnly?'hostText':'hostTutor','permitted','language',actions && 'hostActions',
           native && 'interactive',native && study && 'study',context && 'hostBoard',native && omitCapture && 'noCapture'];
      if(v2){
        const reads=available.filter(t=>['inspect','read_pages','search'].includes(t.function.name));
        const selected=intent==='graph'?nativeTools.slice(0,1):intent==='plan'?nativeTools.slice(1):nativeTools;
        const repairing=data.retryTools===true && (intent==='plan' || intent==='graph');
        available=responding?[]:repairing?selected:intent==='explain'?reads:
          intent==='auto'?[...available,...selected]:[...reads,...selected];
        parts.splice(0,parts.length,'native.core','permitted','language','native.subjects',
          typeof data.tutorMode==='string' && Object.hasOwn(nativeModes,data.tutorMode) && 'mode.'+data.tutorMode,
          !data.image && 'noCapture', context && 'hostBoard', study && 'study',
          data.collect===true && 'native.intake',
          responding ? 'native.respond' : intent==='explain' ? 'native.explain' : 'native.tools',
          !responding && intent!=='explain' && 'native.graph',
          data.interactive===true && 'interactive',
          !responding && intent==='graph' && 'native.graphCall',
          !responding && intent==='plan' && 'native.planCall',
          data.retryTools===true && 'native.retry');
      }
      await streamChatKit({threadId:native?data.threadId:randomUUID(),
        question:context || study?JSON.stringify({question,attachmentPages:pages.length,board:context?.context,study}):question,
        toolResults:{plot_graph:local('数学作图'),canvas_plan:local('预览修改'),read_pages:local('正在读取…'),search:local('正在读取…'),inspect:local('正在读取…'),edit:local('预览修改'),text:local('文字已准备好'),diagram:local('教学图已生成'),sheet:local('Excel 已生成'),previous:local('上一条回答已准备好')},
        streamError:local('AI 回答中断，请重试'),
        ...(adminRoute && req.headers['x-write-model-recipient']==='to-tokens-v1' && {requiredRecipient:'to-tokens-v1'}),
        history:data.history.map(({role,content})=>({role,content})),image:data.image,pages:context?[...pages,...context.pages]:pages,
        instructions:parts.filter(Boolean).map(prompt).join('\n'),
        tools:localizedTutorTools(adminRoute && !data.history.length?available.filter(t=>t.function.name!=='previous'):available,language)},
        res,signal,native?'chatkit':stream?'legacy':'json');
      return;
    }
    const messages=[
      {role:'system',content:['permitted','hostName','metadataLanguage'].map(prompt).join('\n')},
      {role:'user',content:[{type:'text',text:data.context || local('根据所附资料取名')},...content(pages)]}
    ];
    const upstream=await fetch('https://totokens.cc/v1/chat/completions',{method:'POST',redirect:'error',
      headers:{Authorization:'Bearer '+nameKey,'Content-Type':'application/json'},
      signal,
      body:JSON.stringify({model:'gpt-6.2-sol',max_completion_tokens:240,messages,
        response_format:{type:'json_object'}})});
    if(!upstream.ok){await upstream.body?.cancel();throw fail(upstream.status===429?429:502,'AI 服务暂时不可用，请稍后重试');}
    const answer=(await upstream.json()).choices?.[0]?.message?.content;
    if(typeof answer!=='string' || !answer.trim())throw fail(502,'没有收到回答，请重试');
    let names;
    try{names=JSON.parse(answer);}catch{throw fail(502,'未能生成标题');}
    const clean=(v,n)=>typeof v==='string'?Array.from(v.replace(/[\x00-\x1f\x7f/\\:*?"<>|]/g,' ').trim()).slice(0,n).join(''):'';
    res.end(JSON.stringify({board:clean(names?.board,language==='en'?64:24),file:clean(names?.file,language==='en'?80:40),summary:clean(names?.summary,180)}));
  }finally{active--;}
}
createServer({requestTimeout:20000,headersTimeout:15000},(req,res)=>{
  res.setHeader('Content-Type','application/json; charset=utf-8');res.setHeader('Cache-Control','no-store');
  handle(req,res).catch(err=>{
    if(res.destroyed || res.writableEnded)return;
    const message=err.status?err.message:'连接 AI 超时或中断，请重试';
    if(res.headersSent){res.end('event: failure\ndata: '+JSON.stringify(message)+'\n\n');return;}
    res.statusCode=err.status || (err.name==='TimeoutError'?504:502);
    res.end(JSON.stringify({error:message}));
  });
}).listen(Number(process.env.WRITE_PORT || 3984),'127.0.0.1');
