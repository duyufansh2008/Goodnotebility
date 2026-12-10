export type Cell = string | number;
export type Rows = Cell[][];
type Point = [number, number];
export type Diagram = {
  lines: {points:Point[];color:string}[];
  labels: {x:number;y:number;text:string}[];
};
export type Proposal =
  | {kind:'previous';place:true}
  | {kind:'text';place:boolean;text:string}
  | {kind:'diagram';place:boolean;title:string;diagram:Diagram}
  | {kind:'sheet';place:boolean;title:string;rows:Rows};

const string=(v:unknown,max:number):v is string=>typeof v==='string' && !!v.trim() && v.length<=max;
const coord=(v:unknown,max:number)=>typeof v==='number' && Number.isFinite(v) && v>=0 && v<=max;
export function validRows(v:unknown):v is Rows {
  return Array.isArray(v) && v.length>0 && v.length<=60 && v.every(row=>
    Array.isArray(row) && row.length>0 && row.length<=12 && row.every(cell=>
      typeof cell==='number'?Number.isFinite(cell):typeof cell==='string' && cell.length<=240 &&
      !/[\u0000-\u0008\u000b\u000c\u000e-\u001f]/.test(cell)));
}
export function validProposal(value:unknown):value is Proposal {
  const p=value as Proposal|undefined;
  if(!p || typeof p.place!=='boolean')return false;
  if(p.kind==='previous')return p.place;
  if(p.kind==='text')return string(p.text,16000);
  if(!('title' in p) || !string(p.title,64))return false;
  if(p.kind==='sheet')return validRows(p.rows);
  if(p.kind!=='diagram' || !p.diagram)return false;
  const {lines,labels}=p.diagram;
  return Array.isArray(lines) && lines.length>0 && lines.length<=100 &&
    lines.every(l=>l && /^#[a-f0-9]{6}$/i.test(l.color) && Array.isArray(l.points) &&
      l.points.length>=2 && l.points.length<=160 && l.points.every(pt=>
        Array.isArray(pt) && pt.length===2 && coord(pt[0],640) && coord(pt[1],400))) &&
    Array.isArray(labels) && labels.length<=80 && labels.every(l=>l && coord(l.x,640) && coord(l.y,400) && string(l.text,100));
}
