import type {TileAddress} from '../canvas/scene';
import type { GPUStats } from './gpu-work';
import type {Language} from '../../shared/language';
import type { Box, Camera, InkItem, Point, Stroke } from '../ink/ink';
export type PaperFrame = {
  version:number; camera:Camera; dpr:number; w:number; h:number; dirty?:Box; damage:Box; reset:boolean;
  edits:[string,InkItem|null][]; stroke?:Stroke; predicted:Point[]; offset:number;
};
export type PaperRequest={output:OffscreenCanvas;language:Language;detailed:boolean}|{frame:PaperFrame}|{tile:TileAddress;revision:number};
export const paperQueueLimit=2;
export type PaperReply='ready'|'failed'|
  {type:'tile';address:TileAddress;revision:number;image?:ImageBitmap}|
  {type:'drawn';version:number;patch?:ImageBitmap;x:number;y:number;pending:number; cpuMs:number}|
  {type:'capacity'; timing:GPUStats};
