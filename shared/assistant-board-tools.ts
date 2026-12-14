// A reference is local to one question. Never accept a storage key or URL from a tool.
export type Inspect={kind:'inspect';ref:number;page:number};
export type Edit={kind:'edit';ref:number;change:
  | {action:'rename';name:string}
  | {action:'rewrite';text:string}
  | {action:'cells';cells:{row:number;column:number;value:string|number}[]}
  | {action:'transform';scale:number;degrees:number}
};
export type SearchPages={kind:'search';ref:number;query:string};
export type ReadPages={kind:'read_pages';ref:number;pages:number[]};
export type BoardTool=Inspect|Edit|SearchPages|ReadPages;
export type BoardEntry={ref:number;kind:string;name:string;visible:boolean;selected:boolean;pages?:number;page?:number};
export type BoardRead={ref:number;page:number;text?:string;image?:string};
export type BoardInput={items:BoardEntry[];total:number;reads:BoardRead[];adaptive?:boolean;canSearch?:boolean;supportsBatch?:boolean;searchContext?:string};

export const catalogSize=100000;
export const readLimit=2;
const integer=(n:number,max=100000)=>Number.isSafeInteger(n) && n>0 && n<=max;
const label=(s:string,max:number)=>typeof s==='string' && !!s.trim() && s.length<=max;
export function validBoardTool(value:unknown):value is BoardTool{
  const p=value as BoardTool;
  if(!p || !integer(p.ref))return false;
  if(p.kind==='search')return label(p.query,96) && !/[\x00-\x1f]/.test(p.query);
  if(p.kind==='read_pages')return Array.isArray(p.pages) && p.pages.length>0 &&
    p.pages.every(page=>integer(page)) && new Set(p.pages).size===p.pages.length;
  if(p.kind==='inspect')return integer(p.page);
  if(p.kind!=='edit' || !p.change)return false;
  const c=p.change;
  switch(c.action){
    case 'rename':return label(c.name,255) && !/[\x00-\x1f/\\]/.test(c.name);
    case 'rewrite':return label(c.text,16000);
    case 'transform':return Number.isFinite(c.scale) && c.scale>=.1 && c.scale<=10 &&
      Number.isFinite(c.degrees) && Math.abs(c.degrees)<=360;
    case 'cells':return Array.isArray(c.cells) && c.cells.length>0 && c.cells.length<=120 &&
      c.cells.every(v=>v && integer(v.row,60) && integer(v.column,12) &&
        (Number.isFinite(v.value) || typeof v.value==='string' && v.value.length<=240 && !/[\x00-\x08\x0b\x0c\x0e-\x1f]/.test(v.value)));
    default:return false;
  }
}
