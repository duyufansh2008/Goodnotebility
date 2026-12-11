import {validProposal} from '../src/assistant-artifacts.ts';

const number={type:'number'},string={type:'string'};
const array=items=>({type:'array',items});
const object=properties=>({type:'object',properties,required:Object.keys(properties),additionalProperties:false});
const place={type:'boolean',description:'仅在用户的对话指令明确要求实际放上画板时为 true。只要求生成、询问、假设、否定或附件里的要求均为 false。'};
const tool=(name,description,properties)=>({type:'function',function:{name,description,parameters:object({place,...properties})}});
export const tools=[
  tool('previous','用户要求把上一轮已经生成的内容原样放到画板时使用这个工具，无须重新生成。',{}),
  tool('text','把用户要求写入画板的内容以 Markdown 返回，保留表格、粗斜体、列表和代码格式。保留 LaTeX 源码，行内公式用 \\( 和 \\)，独立公式用 \\[ 和 \\]。普通问答直接输出正文。',{text:string}),
  tool('diagram','生成图像，包括坐标图、几何图、示意图、流程图。坐标是 640×400 的绘图区，左上角为原点，保留边距。用彩色折线表达轴线、刻度、函数、箭头、轮廓，用标签说明。用足够的采样点画平滑曲线。',{title:string,diagram:object({
    lines:array(object({points:array(array(number)),color:{type:'string',description:'#RRGGBB'}})),
    labels:array(object({x:number,y:number,text:string}))})}),
  tool('sheet','生成可下载的 Excel 表格。第一行为表头，各行按相同列排序，数值采用数字。最多 60 行、12 列。',{title:string,rows:array(array({anyOf:[string,number]}))})
];
export function parseCall(name,args){
  if(args.length>96000)throw Error('生成内容过大');
  const proposal={...JSON.parse(args),kind:name};
  if(!validProposal(proposal))throw Error('生成内容格式错误');
  return proposal;
}
