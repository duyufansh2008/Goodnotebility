export type Raster = HTMLCanvasElement | OffscreenCanvas;
export type RasterContext = CanvasRenderingContext2D | OffscreenCanvasRenderingContext2D;
export const raster = ():Raster => typeof document==='undefined' ? new OffscreenCanvas(1,1) : document.createElement('canvas');
export const rasterContext=(canvas:Raster,read=false):RasterContext=>{
  const context=canvas.getContext('2d',{willReadFrequently:read});
  if(!context || !('getImageData' in context))throw Error('Canvas 2D unavailable');
  return context;
};
