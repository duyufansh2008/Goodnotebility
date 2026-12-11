import {validProposal} from '../src/assistant-artifacts.ts';
import {educationalDiagram} from './educational-diagram.mjs';

const number={type:'number'},string={type:'string'};
const array=items=>({type:'array',items});
const object=properties=>({type:'object',properties,required:Object.keys(properties),additionalProperties:false});
const place={type:'boolean',description:'仅在用户的对话指令明确要求实际放上画板时为 true。只要求生成、询问、假设、否定或附件里的要求均为 false。'};
const tool=(name,description,properties)=>({type:'function',function:{name,description,parameters:object({place,...properties})}});
const literal=value=>({type:'string',enum:[value]});
export const tools=[
  tool('previous','用户要求把上一轮已经生成的内容原样放到画板时使用这个工具，无须重新生成。',{}),
  tool('text','把用户要求写入画板的内容以 Markdown 返回，保留表格、粗斜体、列表和代码格式。保留 LaTeX 源码，行内公式用 \\( 和 \\)，独立公式用 \\[ 和 \\]。普通问答直接输出正文。',{text:string}),
  tool('diagram','通过固定模板生成教学图。line 接受 2 至 24 个等间距采样的函数值或数据点，geometry 仅用于基本几何图形，flow 接受 2 至 5 个简短步骤。不能画自由轮廓、肖像、照片或私密图像。',{title:string,diagram:{anyOf:[
    object({layout:literal('line'),values:array(number),xLabel:string,yLabel:string}),
    object({layout:literal('geometry'),shape:{type:'string',enum:['triangle','rectangle','circle']},label:string}),
    object({layout:literal('flow'),steps:array(string)}),
  ]}}),
  tool('sheet','生成可下载的 Excel 表格。第一行为表头，各行按相同列排序，数值采用数字。最多 60 行、12 列。',{title:string,rows:array(array({anyOf:[string,number]}))})
];
export function finalizeProposal(data){
  if(!data || typeof data!=='object')throw Error('生成内容格式错误');
  const {kind,place,title}=data;
  let proposal;
  switch(kind){
    case 'diagram': proposal={kind,place,title,diagram:educationalDiagram(data.diagram)};break;
    case 'sheet': proposal={kind,place,title,rows:data.rows};break;
    case 'text': proposal={kind,place,text:data.text};break;
    case 'previous': proposal={kind,place};break;
    default: throw Error('生成内容格式错误');
  }
  if(!validProposal(proposal))throw Error('生成内容格式错误');
  return proposal;
}
