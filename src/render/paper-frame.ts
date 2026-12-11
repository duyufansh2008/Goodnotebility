import type {Language} from '../language';
import type { Box, Camera, InkItem, Point, Stroke } from '../ink';
export type PaperFrame = {
  camera:Camera; dpr:number; w:number; h:number; dirty?:Box; damage:Box; reset:boolean;
  edits:[string,InkItem|null][]; stroke?:Stroke; predicted:Point[]; offset:number; quality:number;
};
export type PaperRequest={output:OffscreenCanvas;language:Language}|{frame:PaperFrame};
export type PaperReply='ready'|'drawn'|'failed';
