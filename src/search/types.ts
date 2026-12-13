import type {Box,Stroke} from '../ink/ink';
export type Model='small'|'medium';
export type Source='title'|'text'|'file'|'page'|'ink';
export type Hit={board:number;kind:Source;text:string;id?:string;page?:number;box?:Box;region?:Box;approximate?:boolean};
export type Row=Omit<Hit,'board'> & {key?:string;alternatives?:string[]};
export type Status={enabled:boolean;model:Model;stage:'off'|'download'|'load'|'index'|'ready'|'failed';progress:number;note:string;backend?:string};
export type Operation={op:'init';model:Model;gpu:boolean}|{op:'ink';strokes:Stroke[];previous:Row[]}|{op:'scan';image:ImageBitmap};
export type Reply={id:number;heartbeat?:boolean;result?:Row[];error?:string;progress?:number;backend?:string};
export type LocalSearch={
  settings:(enabled:boolean,model:Model,clear?:boolean)=>void;
  find:(q:string)=>Hit[];
  recognize:(strokes:Stroke[])=>Promise<string>;
};
