export type RenderMode='auto'|'previous'|'webgpu';
export type DeviceClass='ipad'|'iphone'|'other';
export type RenderSettings={mode:RenderMode;powerSaving:boolean;recording:boolean;share:boolean};
export const settingsKey:string;
export const baselineRevision:string;
export function readRenderSettings():RenderSettings;
export function deviceClass():DeviceClass;
export function renderVariant(mode?:RenderMode):'previous'|'current';
