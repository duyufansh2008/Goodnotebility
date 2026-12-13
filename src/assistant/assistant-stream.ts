import {tr} from '../locales/i18n.ts';
import {validBoardTool,type BoardTool} from '../../shared/assistant-board-tools';
import {validProposal,type Proposal} from '../../shared/assistant-artifacts';
import {EventSourceParserStream} from 'eventsource-parser/stream';

/** Project official ChatKit events into the canvas view, including native tool effects. */
export async function readReply(response:Response,thinking:()=>void,append:(text:string)=>void) {
  if(!response.ok || !response.headers.get('content-type')?.includes('text/event-stream') || !response.body){
    const data=await response.json().catch(()=>null);
    throw Error(tr(data?.error || "未能开始回答，请重试"));
  }
  const reader=response.body.pipeThrough(new TextDecoderStream())
    .pipeThrough(new EventSourceParserStream({maxBufferSize:256*1024})).getReader();
  let proposal:Proposal|BoardTool|undefined,finished=false;
  const streamed=new Set<string>();
  try{
    for(;;){
      const {value,done}=await reader.read();
      if(done){
        if(finished || proposal)return proposal;
        throw Error(tr("连接已中断，请重试"));
      }
      const event=JSON.parse(value.data);
      if(event.type==='error')throw Error(tr(event.message || "AI 回答中断，请重试"));
      if(event.type==='thread.created' || event.type==='progress_update')thinking();
      if(event.type==='thread.item.updated' && event.update?.type==='assistant_message.content_part.text_delta'){
        append(event.update.delta);streamed.add(event.item_id);
      }
      if(event.type==='thread.item.done' && event.item?.type==='assistant_message'){
        if(!streamed.has(event.item.id))append(event.item.content.map((c:{text?:string})=>c.text || '').join(''));
        finished=true;
      }
      if(event.type==='client_effect' && event.name==='canvas.proposal'){
        if(proposal || (!validProposal(event.data) && !validBoardTool(event.data)))throw Error(tr("生成的画板内容无效"));
        proposal=event.data;
      }
    }
  }finally{await reader.cancel().catch(()=>{});reader.releaseLock();}
}
