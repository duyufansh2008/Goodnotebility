import {request} from 'node:http';
import {Readable} from 'node:stream';
import {pipeline} from 'node:stream/promises';
import {EventSourceParserStream} from 'eventsource-parser/stream';
import {finalizeProposal} from './canvas-tools.mjs';

async function* canvasEvents(upstream,tools,errorMessage){
  const events=Readable.toWeb(upstream).pipeThrough(new TextDecoderStream()).pipeThrough(new EventSourceParserStream({maxBufferSize:256*1024}));
  for await(const frame of events){
    const event=JSON.parse(frame.data);
    if(event.type==='client_effect'){
      if(event.name!=='canvas.proposal' || !tools.length)continue;
      if(!tools.some(t=>t.function.name===event.data?.kind)){yield {type:'error',message:errorMessage,allow_retry:true};return;}
      try{event.data=finalizeProposal(event.data);}
      catch{yield {type:'error',message:errorMessage,allow_retry:true};return;}
    }
    yield event;
  }
}

// Older cached canvases use named SSE events or JSON. Both consume the same ChatKit run.
async function legacyResponse(events,res,streaming,toolResults){
  const send=(name,data)=>res.write('event: '+name+'\ndata: '+JSON.stringify(data)+'\n\n');
  if(streaming)send('thinking',null);
  let answer='',completed=false;
  for await(const event of events){
    if(event.type==='error')throw Error('ChatKit response interrupted');
    if(event.update?.type==='assistant_message.content_part.text_delta'){
      answer+=event.update.delta;
      if(streaming)send('delta',event.update.delta);
    }
    if(event.type==='thread.item.done' && event.item.type==='assistant_message')completed=true;
    if(event.type==='client_effect' && event.name==='canvas.proposal' && streaming){
      send('proposal',event.data);
      if(!answer)send('delta',event.data.text || event.data.title || toolResults[event.data.kind]);
      completed=true;
    }
  }
  if(!completed)throw Error('Incomplete ChatKit response');
  if(streaming){send('done',null);res.end();}
  else res.end(JSON.stringify({answer}));
}

async function* chatkitFrames(events){
  for await(const event of events)yield 'data: '+JSON.stringify(event)+'\n\n';
}

export async function confirmedNativeRecipient(){
  return new Promise(resolve=>{
    const req=request({socketPath:process.env.WRITE_CHATKIT_SOCKET || '/run/milesbar-write-chatkit/api.sock',
      path:'/recipient',method:'GET',signal:AbortSignal.timeout(4000)},reply=>{
        reply.resume(); resolve(reply.statusCode===204);
    });
    req.on('error',()=>resolve(false));
    req.end();
  });
}

export async function streamChatKit(context,res,signal,protocol){
  const body=JSON.stringify(context);
  const upstream=await new Promise((resolve,reject)=>{
    const req=request({socketPath:process.env.WRITE_CHATKIT_SOCKET || '/run/milesbar-write-chatkit/api.sock',
      path:'/chat',method:'POST',signal,headers:{'Content-Type':'application/json','Content-Length':Buffer.byteLength(body)}},resolve);
    req.on('error',reject);
    req.end(body);
  });
  if(upstream.statusCode!==200 || !upstream.headers['content-type']?.startsWith('text/event-stream')){
    upstream.destroy();
    throw Error('ChatKit unavailable');
  }
  if(protocol!=='json'){
    res.setHeader('Content-Type','text/event-stream; charset=utf-8');
    res.setHeader('Cache-Control','no-store, no-transform');
    res.setHeader('X-Accel-Buffering','no');
    res.flushHeaders();
  }
  const events=canvasEvents(upstream,context.tools,context.streamError);
  if(protocol==='chatkit')await pipeline(Readable.from(chatkitFrames(events)),res,{signal});
  else await legacyResponse(events,res,protocol==='legacy',context.toolResults);
}
