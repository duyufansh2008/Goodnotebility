import type { GPUStats } from './gpu-work';
export type Rect = { x: number; y: number; w: number; h: number };
export type GlassImages<T> = { back?: T; front?: T; around?: T };
export type GlassFrame = {
  id: number;
  width: number;
  height: number;
  values: Float32Array<ArrayBuffer>;
  front: boolean;
  around: boolean;
  frost: number;
  clip: Rect | null;
};
export type WorkerRequest =
  | { type: 'init'; detailed:boolean }
  | { type: 'remove'; id: number }
  | { type: 'draw'; frame: GlassFrame; images: GlassImages<ImageBitmap> };
export type WorkerReply =
  | { type: 'ready' | 'failed' }
  | { type: 'frame'; id: number; image: ImageBitmap }
  | { type: 'complete'; id:number; timing:GPUStats };
