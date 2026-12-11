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
  part?:Rect|null;
  reflection?:{settled:boolean;begun:boolean;blend?:{dx:number;dy:number;share:number}};
};
