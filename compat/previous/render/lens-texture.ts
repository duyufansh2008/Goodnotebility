import type { Box, Camera } from '../ink/ink';

export type LensAtlas={canvas:HTMLCanvasElement;origin:Camera;width:number;height:number;version:number;damage?:Box;paint:(x:number,y:number,w:number,h:number)=>void};

// Keep a padded piece of the paper texture around this toolbar. A pan changes
// the UV coordinates. New territory and edits transfer only the pixels needed here.
export function lensTexture(gl:WebGL2RenderingContext){
  const texture=gl.createTexture();
  gl.bindTexture(gl.TEXTURE_2D,texture);
  gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_S,gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_T,gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MIN_FILTER,gl.LINEAR_MIPMAP_LINEAR);
  let previous:LensAtlas|undefined;
  let left=0,top=0,width=0,height=0,storageWidth=0,storageHeight=0;
  function update(atlas:LensAtlas,view:Camera,x:number,y:number,w:number,h:number){
    const image=atlas.canvas,k=atlas.origin.zoom/view.zoom;
    const sx=image.width/atlas.width,sy=image.height/atlas.height;
    const bx=((view.x-atlas.origin.x)*atlas.origin.zoom+x*k)*sx;
    const by=((view.y-atlas.origin.y)*atlas.origin.zoom+y*k)*sy;
    const bw=w*k*sx,bh=h*k*sy;
    const outside=bx<left || by<top || bx+bw>left+width || by+bh>top+height;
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
        if(width!==storageWidth || height!==storageHeight){
          gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,width,height,0,gl.RGBA,gl.UNSIGNED_BYTE,null);
          storageWidth=width;storageHeight=height;
        }
        // WebGL2 can upload a subrectangle straight from the atlas. Keep rows
        // top-down and flip the sampling coordinates instead of copying pixels.
        atlas.paint(dx,dy,dw,dh);
        gl.pixelStorei(gl.UNPACK_SKIP_PIXELS,dx);
        gl.pixelStorei(gl.UNPACK_SKIP_ROWS,dy);
        gl.texSubImage2D(gl.TEXTURE_2D,0,dx-left,dy-top,dw,dh,gl.RGBA,gl.UNSIGNED_BYTE,image);
        gl.pixelStorei(gl.UNPACK_SKIP_PIXELS,0);
        gl.pixelStorei(gl.UNPACK_SKIP_ROWS,0);
        gl.generateMipmap(gl.TEXTURE_2D);
      }
      previous=atlas;
    }
    return {x:(bx-left)/width,y:(by-top)/height,sx:k*sx/width,sy:k*sy/height,pixels:k*sx};
  }
  return {update,close:()=>gl.deleteTexture(texture)};
}
