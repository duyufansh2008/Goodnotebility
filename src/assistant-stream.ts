import {validProposal,type Proposal} from './assistant-artifacts';
import { EventSourceParserStream } from 'eventsource-parser/stream';

export async function readReply(response:Response,thinking:()=>void,append:(text:string)=>void) {
  if(!response.ok || !response.headers.get('content-type')?.includes('text/event-stream') || !response.body){
    const data=await response.json().catch(()=>null);
    throw Error(data?.error || '未能开始回答，请重试');
  }
  const reader=response.body.pipeThrough(new TextDecoderStream())
    .pipeThrough(new EventSourceParserStream({maxBufferSize:128*1024})).getReader();
  let proposal:Proposal|undefined;
  try{
    for(;;){
      const {value,done}=await reader.read();
      if(done)throw Error('连接已中断，请重试');
      switch(value.event){
        case 'thinking':thinking();break;
        case 'delta':append(JSON.parse(value.data));break;
        case 'failure':throw Error(JSON.parse(value.data));
        case 'proposal':{
          const parsed:unknown=JSON.parse(value.data);
          if(!validProposal(parsed) || proposal)throw Error('生成的画板内容无效');
          proposal=parsed;break;
        }
        case 'done':return proposal;
      }
    }
  }finally{await reader.cancel().catch(()=>{});reader.releaseLock();}
}
