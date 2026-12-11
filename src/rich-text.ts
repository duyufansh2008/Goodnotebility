import {Marked,type Token,type Tokens} from 'marked';
import {mathSpans} from './math-syntax.ts';

export type Span={text:string;bold?:boolean;italic?:boolean;strike?:boolean;code?:boolean;href?:string;math?:{tex:string;display:boolean}};
export type Alignment='left'|'center'|'right'|null;
export type Block=
  | {kind:'line';spans:Span[];depth:number;heading?:number;quote?:boolean;code?:boolean}
  | {kind:'table';rows:Span[][][];align:Alignment[];depth:number}
  | {kind:'rule';depth:number};

const markdown=new Marked({gfm:true,breaks:true,extensions:[{
  name:'formula',level:'inline',
  start:source=>source.search(/[\\$]/),
  tokenizer(source){
    if(!/^(?:\\[([]|\$)/.test(source))return;
    const span=mathSpans(source).next().value;
    if(span?.start===0)return {type:'formula',raw:source.slice(0,span.end),tex:span.tex,display:span.display};
  }
}]});

function inlines(tokens:Token[],style:Omit<Span,'text'>={}):Span[]{
  const out:Span[]=[];
  for(const t of tokens){
    if(t.type==='strong' || t.type==='em' || t.type==='del'){
      out.push(...inlines(t.tokens??[],{...style,[{strong:'bold',em:'italic',del:'strike'}[t.type]]:true}));
    }else if(t.type==='link'){
      const href=/^(https?:\/\/|mailto:)/i.test(t.href)?t.href:undefined;
      out.push(...inlines(t.tokens??[],{...style,href}));
    }else if(t.type==='formula')out.push({...style,text:t.raw,math:{tex:t.tex,display:t.display}});
    else out.push({...style,text:t.type==='br'?'\n':'text' in t?t.text:t.raw,...(t.type==='codespan' && {code:true})});
  }
  return out;
}

export function richBlocks(source:string):Block[]{
  // Keep literal spacing and legacy plain notes on the inexpensive path.
  if(!/[\\$*_~#|\x60[<>!&]|(?:^|\n)\s*(?:[-+] |\d+[.)] |---)/.test(source))
    return [{kind:'line',depth:0,spans:[{text:source}]}];
  const blocks:Block[]=[];
  function visit(tokens:Token[],depth=0,quote=false){
    for(const t of tokens){
      if(t.type==='table'){
        const table=t as Tokens.Table;
        blocks.push({kind:'table',depth,align:table.align,rows:[table.header,...table.rows].map((row,i)=>
          row.map(cell=>inlines(cell.tokens,i===0?{bold:true}:{})))});
      }else if(t.type==='list'){
        const list=t as Tokens.List;
        list.items.forEach((item,i)=>{
          const start=blocks.length;
          visit(item.tokens,depth+1,quote);
          const first=blocks[start],prefix=list.ordered?(Number(list.start)+i)+'. ':'• ';
          if(first?.kind==='line')first.spans.unshift({text:prefix});
          else blocks.splice(start,0,{kind:'line',depth:depth+1,spans:[{text:prefix}]});
        });
      }else if(t.type==='blockquote')visit(t.tokens??[],depth+1,true);
      else if(t.type==='hr')blocks.push({kind:'rule',depth});
      else if(t.type!=='space' && t.type!=='def'){
        const heading=t.type==='heading'?t.depth:undefined,code=t.type==='code';
        const spans='tokens' in t && t.tokens?inlines(t.tokens,heading?{bold:true}:{}):[{text:'text' in t?t.text:t.raw,code}];
        blocks.push({kind:'line',depth,quote,heading,code,spans});
      }
    }
  }
  visit(markdown.lexer(source));
  return blocks;
}
