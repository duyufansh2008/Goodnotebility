import type { Rect } from './frame';
import type { Box, Camera } from '../ink/ink';

export type LensAtlas={canvas:HTMLCanvasElement;origin:Camera;width:number;height:number;version:number;damage?:Box;paint:(x:number,y:number,w:number,h:number)=>void};

// Keep a padded piece of the paper texture around this toolbar. A pan changes
// the UV coordinates. New territory and edits transfer only the pixels needed here.
export function lensTexture(upload:(image:HTMLCanvasElement,w:number,h:number,part:Rect,x:number,y:number)=>void){
  let previous:LensAtlas|undefined;
  let left=0,top=0,width=0,height=0;
  function update(atlas:LensAtlas,view:Camera,x:number,y:number,w:number,h:number){
    const image=atlas.canvas,k=atlas.origin.zoom/view.zoom;
    const sx=image.width/atlas.width,sy=image.height/atlas.height;
    const bx=((view.x-atlas.origin.x)*atlas.origin.zoom+x*k)*sx;
    const by=((view.y-atlas.origin.y)*atlas.origin.zoom+y*k)*sy;
    const bw=w*k*sx,bh=h*k*sy;
    // A lens can extend beyond the paper at a viewport edge. Re-uploading
    // the same clamped patch cannot provide any additional pixels there.
    const outside=Math.max(0,bx)<left || Math.max(0,by)<top ||
      Math.min(image.width,bx+bw)>left+width || Math.min(image.height,by+bh)>top+height;
    const relocate=!previous || previous.origin!==atlas.origin || outside;
    if(relocate){
      width=Math.min(image.width,Math.ceil(bw+192*sx));
      height=Math.min(image.height,Math.ceil(bh+512*sy));
      left=Math.max(0,Math.min(image.width-width,Math.floor(bx-(width-bw)/2)));
      top=Math.max(0,Math.min(image.height-height,Math.floor(by-(height-bh)/2)));
    }
    if(relocate || previous!==atlas){
      const damage=!relocate && previous?.version===atlas.version-1 && atlas.damage ? atlas.damage :
        {x:left,y:top,right:left+width,bottom:top+height};
      const dx=Math.max(left,damage.x),dy=Math.max(top,damage.y);
      const dw=Math.min(left+width,damage.right)-dx,dh=Math.min(top+height,damage.bottom)-dy;
      if(dw>0 && dh>0){
        atlas.paint(dx,dy,dw,dh);
        upload(image,width,height,{x:dx,y:dy,w:dw,h:dh},dx-left,dy-top);
      }
      previous=atlas;
    }
    return {x:(bx-left)/width,y:(by-top)/height,sx:k*sx/width,sy:k*sy/height,pixels:k*sx};
  }
  return update;
}
