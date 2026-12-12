import type { GPUStats } from './gpu-work';
import type {Language} from '../language';
import type { Box, Camera, InkItem, Point, Stroke } from '../ink';
export type PaperFrame = {
  camera:Camera; dpr:number; w:number; h:number; dirty?:Box; damage:Box; reset:boolean;
  edits:[string,InkItem|null][]; stroke?:Stroke; predicted:Point[]; offset:number;
};
export type PaperRequest={output:OffscreenCanvas;language:Language;detailed:boolean}|{frame:PaperFrame};
export const paperQueueLimit=2;
export type PaperReply='ready'|'failed'|
  {type:'drawn'; pending:number; cpuMs:number}|
  {type:'capacity'; timing:GPUStats};
