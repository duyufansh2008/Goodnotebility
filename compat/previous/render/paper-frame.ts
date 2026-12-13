import type {GPUStats} from './gpu-work';
import type {Language} from '../../shared/language';
import type { Box, Camera, InkItem, Point, Stroke } from '../ink/ink';
export type PaperFrame = {
  camera:Camera; dpr:number; w:number; h:number; dirty?:Box; damage:Box; reset:boolean;
  edits:[string,InkItem|null][]; stroke?:Stroke; predicted:Point[]; offset:number; quality:number;
};
export type PaperRequest={output:OffscreenCanvas;language:Language;detailed:boolean}|{frame:PaperFrame};
export type PaperReply='ready'|'drawn'|'failed'|{timing:GPUStats};
