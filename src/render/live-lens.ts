// Each toolbar shares a compositor surface and one resident texture across its lenses.
// Their geometry, shading and lighting parameters come from the mounted Liquid Glass views.
import fragment from './glass.frag?raw';
import layout from './generated/layout.json';
import type { Box, Camera } from '../ink';
import type { GlassFrame } from './frame';

import { detailedRendering,recordRenderLayer } from './pacing';
import { lensTexture, type LensAtlas } from './lens-texture';

const slots:Record<string,number>=layout.uniforms;
type Lens={revision:number;display:HTMLCanvasElement;values?:Float32Array;w:number;h:number};
const backdrops=new WeakMap<HTMLCanvasElement,Lens>();
const displays=new Map<HTMLCanvasElement,Lens>();
const gpuViews=new Map<number,Lens>();

export function recordLensGPU(frame:GlassFrame,back?:HTMLCanvasElement){
  if(back){
    const owner=backdrops.get(back);
    if(owner)gpuViews.set(frame.id,owner);
    backdrops.delete(back);
  }
  const lens=gpuViews.get(frame.id);
  if(lens){
    (lens.values??=new Float32Array(frame.values.length)).set(frame.values);
    lens.revision++;lens.w=frame.width;lens.h=frame.height;
  }
}
export function recordLensGL(display:HTMLCanvasElement,names:string[],values:number[]){
  const lens=displays.get(display);
  if(!lens)return;
  const state=lens.values??=new Float32Array(Object.keys(slots).length*4);
  for(let i=0;i<names.length;i++){
    const at=slots[names[i]]*4;
    for(let n=0;n<4;n++)state[at+n]=values[i*4+n];
  }
  lens.revision++;lens.w=display.width;lens.h=display.height;
}

function compositor(group:HTMLElement){
  const lenses:Lens[]=[];
  const canvas=document.createElement('canvas');
  canvas.className='live-lenses';canvas.hidden=true;canvas.setAttribute('aria-hidden','true');
  const gl=canvas.getContext('webgl2',{alpha:true,premultipliedAlpha:true,antialias:false,depth:false,stencil:false,powerPreference:'low-power'});
  if(!gl)return;
  const program=gl.createProgram()!;
  function attach(type:number,source:string){
    const shader=gl!.createShader(type)!;
    gl!.shaderSource(shader,source);gl!.compileShader(shader);gl!.attachShader(program,shader);gl!.deleteShader(shader);
  }
  attach(gl.VERTEX_SHADER,'#version 300 es\nvoid main(){vec2 p=vec2((gl_VertexID<<1)&2,gl_VertexID&2);gl_Position=vec4(p*2.-1.,0.,1.);}' );
  attach(gl.FRAGMENT_SHADER,'#version 300 es\n#define PAPER_LENS\n'+fragment.slice(fragment.indexOf('\n')+1));
  gl.linkProgram(program);
  if(!gl.getProgramParameter(program,gl.LINK_STATUS)){gl.deleteProgram(program);return;}
  gl.useProgram(program);
  const bindings:{at:number;loc:WebGLUniformLocation;size:number}[]=[];
  for(let i=0,count=gl.getProgramParameter(program,gl.ACTIVE_UNIFORMS);i<count;i++){
    const u=gl.getActiveUniform(program,i)!;
    for(let j=0;j<u.size;j++){
      const name=u.name.replace('[0]','['+j+']'),at=slots[name];
      if(at===undefined || u.type===gl.SAMPLER_2D)continue;
      const size=u.type===gl.FLOAT_VEC4?4:u.type===gl.FLOAT_VEC3?3:u.type===gl.FLOAT_VEC2?2:1;
      bindings.push({at:at*4,loc:gl.getUniformLocation(program,name)!,size});
    }
  }
  const held=new Float32Array(Object.keys(slots).length*4).fill(NaN);
  const uv=gl.getUniformLocation(program,'uPaperUV'),lod=gl.getUniformLocation(program,'uPaperLod');
  const viewport=gl.getUniformLocation(program,'uPaperViewport');
  const back=lensTexture(gl);
  gl.enable(gl.BLEND);gl.blendFunc(gl.ONE,gl.ONE_MINUS_SRC_ALPHA);
  const max=gl.getParameter(gl.MAX_TEXTURE_SIZE) as number;
  let uploaded:LensAtlas|undefined,lastView:Camera|undefined,lastShape=-1,lastX=0,lastY=0;
  const hide=()=>{lastView=undefined;canvas.hidden=true;for(const lens of lenses)lens.display.hidden=false;};
  canvas.addEventListener('webglcontextlost',hide);
  group.prepend(canvas);
  return {
    lenses,
    draw(atlas:LensAtlas,camera:Camera){
      if(gl.isContextLost()){hide();return;}
      const rect=group.getBoundingClientRect();
      const originX=rect.left-8,originY=rect.top-8,width=rect.width+16,height=rect.height+16;
      const dpr=Math.min(devicePixelRatio||1,2,max/Math.max(width,height),Math.sqrt(4*1024*1024/(width*height)));
      const w=Math.max(1,Math.round(width*dpr)),h=Math.max(1,Math.round(height*dpr));

      const shape=lenses.reduce((n,lens)=>n+lens.revision,0);
      if(!canvas.hidden && uploaded===atlas && lastView?.x===camera.x && lastView.y===camera.y && lastView.zoom===camera.zoom &&
         shape===lastShape && originX===lastX && originY===lastY && canvas.width===w && canvas.height===h)return;
      const started=detailedRendering?performance.now():0;
      lastView={...camera};lastShape=shape;lastX=originX;lastY=originY;
      if(canvas.width!==w)canvas.width=w;
      if(canvas.height!==h)canvas.height=h;
      const patch=back.update(atlas,camera,originX,originY,width,height);
      uploaded=atlas;
      gl.clear(gl.COLOR_BUFFER_BIT);
      // Background glass is below the selected tool's lens regardless of Svelte mount order.
      for(const {display,values,w:lw,h:lh} of lenses){
        const host=display.parentElement;
        if(!host || !values || !host.hasAttribute('data-glass-ready'))continue;
        const box=host.getBoundingClientRect(),cssW=parseFloat(display.style.width),cssH=parseFloat(display.style.height);
        if(!(cssW>0 && cssH>0) || lw!==display.width || lh!==display.height){display.hidden=false;continue;}
        const x=box.left+host.clientLeft+parseFloat(display.style.left),y=box.top+host.clientTop+parseFloat(display.style.top);
        for(const {at,loc,size} of bindings){
          const a=values[at],b=values[at+1],c=values[at+2],d=values[at+3];
          if(held[at]===a && held[at+1]===b && held[at+2]===c && held[at+3]===d)continue;
          held[at]=a;held[at+1]=b;held[at+2]=c;held[at+3]=d;
          if(size===1)gl.uniform1f(loc,a);else if(size===2)gl.uniform2f(loc,a,b);
          else if(size===3)gl.uniform3f(loc,a,b,c);else gl.uniform4f(loc,a,b,c,d);
        }
        const u=patch.x+(x-originX)*patch.sx,v=patch.y+(y-originY)*patch.sy;
        const sw=cssW*patch.sx,sh=cssH*patch.sy;
        gl.uniform4f(uv,u,v+sh,sw,-sh);gl.uniform1f(lod,Math.log2(cssW*patch.pixels/lw));
        const left=Math.round((x-originX)*w/width),bottom=h-Math.round((y-originY+cssH)*h/height);
        const vw=Math.round(cssW*w/width),vh=Math.round(cssH*h/height);
        gl.uniform4f(viewport,left,bottom,lw/vw,lh/vh);
        gl.viewport(left,bottom,vw,vh);
        gl.drawArrays(gl.TRIANGLES,0,3);
        display.hidden=true;
      }
      canvas.hidden=!lenses.some(lens=>lens.display.hidden);
      if(detailedRendering)recordRenderLayer('glass-atlas',performance.now()-started);
    },
    hide,
    get visible(){return !canvas.hidden;},
    close(){hide();canvas.remove();back.close();gl.deleteProgram(program);gl.getExtension('WEBGL_lose_context')?.loseContext();}
  };
}
const groups=new Map<HTMLElement,NonNullable<ReturnType<typeof compositor>>>();
export function drawPaperLenses(atlas:LensAtlas,camera:Camera){
  for(const screen of groups.values())screen.draw(atlas,camera);
}
export function previewInk(area:Box){
  for(const [group,screen] of groups){
    if(!screen.visible)continue;
    const box=group.getBoundingClientRect();
    if(area.right>box.left-8 && area.x<box.right+8 && area.bottom>box.top-8 && area.y<box.bottom+8)screen.hide();
  }
}
export function liveLens(display:HTMLCanvasElement){
  const host=display.parentElement!,group=host.closest<HTMLElement>('.tools,.edits')!;
  const screen=groups.get(group) ?? compositor(group);
  if(!screen)return;
  groups.set(group,screen);
  const lens:Lens={display,w:0,h:0,revision:0};
  if(host===group)screen.lenses.unshift(lens);else screen.lenses.push(lens);
  displays.set(display,lens);
  return {
    observe(back:HTMLCanvasElement){backdrops.set(back,lens);},
    close(){
      for(const [id,owner] of gpuViews)if(owner===lens)gpuViews.delete(id);
      displays.delete(display);screen.lenses.splice(screen.lenses.indexOf(lens),1);
      if(!screen.lenses.length){screen.close();groups.delete(group);}
    }
  };
}
