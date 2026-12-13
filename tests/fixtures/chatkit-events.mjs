// Minimal fixtures with the same envelope and payload as chatkit-python.
export function frame(type,data){
  const events={
    thinking:{type:'progress_update',text:'分析画板'},
    delta:{type:'thread.item.updated',item_id:'message',update:{type:'assistant_message.content_part.text_delta',content_index:0,delta:data}},
    proposal:{type:'client_effect',name:'canvas.proposal',data},
    done:{type:'thread.item.done',item:{type:'assistant_message',id:'message',content:[]}},
    failure:{type:'error',message:data,allow_retry:true}
  };
  return 'data: '+JSON.stringify(events[type])+'\n\n';
}
