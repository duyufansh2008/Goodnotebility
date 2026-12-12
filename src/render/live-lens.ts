// Each toolbar shares a compositor surface and one resident texture across its lenses.
// Their geometry, shading and lighting parameters come from the mounted Liquid Glass views.
import fragment from './glass.frag?raw';
import layout from './generated/layout.json';
import type { Box, Camera } from '../ink';
import type { Rect } from './frame';
import type { openWebGPU } from './webgpu';
import { detailedRendering,recordRenderLayer } from './pacing';
import { lensTexture, type LensAtlas } from './lens-texture';

const slots:Record<string,number>=layout.uniforms;
type Lens={revision:number;display:HTMLCanvasElement;values?:Float32Array;w:number;h:number};
type LensDraw={rect:Rect;values:Float32Array};
type AtlasRenderer={
  max:number;
  upload(image:HTMLCanvasElement,w:number,h:number,area:Rect,x:number,y:number):void;
  draw(lenses:LensDraw[]):boolean;
  close():void;
};
const displays=new Map<HTMLCanvasElement,Lens>();
let backend:Awaited<ReturnType<typeof openWebGPU>>|null|undefined;
let reason:string|undefined;
export function recordLens(display:HTMLCanvasElement,values:Float32Array){
  const lens=displays.get(display);
  if(!lens)return;
  if(lens.w===display.width && lens.h===display.height && lens.values &&
    values.subarray(0,slots.uPaperUV*4).every((value,i)=>value===lens.values![i]))return;
  lens.values=values;lens.revision++;lens.w=display.width;lens.h=display.height;
}

function webglAtlas(canvas:HTMLCanvasElement):AtlasRenderer|undefined{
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
  const texture=gl.createTexture();
  gl.bindTexture(gl.TEXTURE_2D,texture);
  gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_S,gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_T,gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MAG_FILTER,gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MIN_FILTER,gl.LINEAR_MIPMAP_LINEAR);
  gl.enable(gl.BLEND);gl.blendFunc(gl.ONE,gl.ONE_MINUS_SRC_ALPHA);
  let width=0,height=0;
  return {
    max:gl.getParameter(gl.MAX_TEXTURE_SIZE) as number,
    upload(image,w,h,area,x,y){
      if(width!==w || height!==h){
        width=w;height=h;
        gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,w,h,0,gl.RGBA,gl.UNSIGNED_BYTE,null);
      }
      gl.pixelStorei(gl.UNPACK_SKIP_PIXELS,area.x);
      gl.pixelStorei(gl.UNPACK_SKIP_ROWS,area.y);
      gl.texSubImage2D(gl.TEXTURE_2D,0,x,y,area.w,area.h,gl.RGBA,gl.UNSIGNED_BYTE,image);
      gl.pixelStorei(gl.UNPACK_SKIP_PIXELS,0);
      gl.pixelStorei(gl.UNPACK_SKIP_ROWS,0);
      gl.generateMipmap(gl.TEXTURE_2D);
    },
    draw(lenses){
      if(gl.isContextLost())return false;
      gl.clear(gl.COLOR_BUFFER_BIT);
      for(const {rect,values} of lenses){
        for(const {at,loc,size} of bindings){
          const a=values[at],b=values[at+1],c=values[at+2],d=values[at+3];
          if(held[at]===a && held[at+1]===b && held[at+2]===c && held[at+3]===d)continue;
          held[at]=a;held[at+1]=b;held[at+2]=c;held[at+3]=d;
          if(size===1)gl.uniform1f(loc,a);else if(size===2)gl.uniform2f(loc,a,b);
          else if(size===3)gl.uniform3f(loc,a,b,c);else gl.uniform4f(loc,a,b,c,d);
        }
        gl.viewport(rect.x,canvas.height-rect.y-rect.h,rect.w,rect.h);
        gl.drawArrays(gl.TRIANGLES,0,3);
      }
      return lenses.length>0;
    },
    close(){
      gl.deleteTexture(texture);gl.deleteProgram(program);gl.getExtension('WEBGL_lose_context')?.loseContext();
    }
  };
}

function compositor(group:HTMLElement){
  const lenses:Lens[]=[];
  let canvas:HTMLCanvasElement|undefined,renderer:AtlasRenderer|undefined;
  let update:ReturnType<typeof lensTexture>|undefined;
  let uploaded:LensAtlas|undefined,lastView:Camera|undefined,lastShape=-1,lastX=0,lastY=0;
  // Layout is independent of the camera. Reuse the measured screen boxes
  // across a gesture and invalidate them on geometry changes or animation.
  let bounds:DOMRect|undefined;
  const boxes=new Map<HTMLElement,{x:number;y:number}>();
  function invalidate(){bounds=undefined;boxes.clear();lastShape=-1;}
  const resize=new ResizeObserver(invalidate);
  resize.observe(group);
  const mutation=new MutationObserver(records=>{
    if(records.some(r=>!(r.target instanceof HTMLCanvasElement)))invalidate();
  });
  mutation.observe(group,{attributes:true,subtree:true,childList:true,attributeFilter:['style','class']});
  const layoutEvents=new AbortController();
  let animated=false;
  function animation(event:Event){
    if(event.target!==group)return;
    animated=group.getAnimations().some(a=>a.playState==='running');
    invalidate();
  }
  for(const event of ['animationstart','animationend','animationcancel','transitionrun','transitionend','transitioncancel'])
    group.addEventListener(event,animation,{signal:layoutEvents.signal});
  for(const event of ['resize','orientationchange','scroll'])window.addEventListener(event,invalidate,{passive:true,signal:layoutEvents.signal});
  function measure(){
    if(!bounds)bounds=group.getBoundingClientRect();
    return bounds;
  }
  function dispose(){
    resize.disconnect();mutation.disconnect();layoutEvents.abort();reset();
  }
  function hide(){
    lastView=undefined;
    if(canvas)canvas.hidden=true;
    for(const lens of lenses)lens.display.hidden=false;
  }
  function reset(){
    hide();
    const previous=canvas;
    canvas=undefined;
    renderer?.close();renderer=undefined;update=undefined;
    previous?.remove();
  }
  function open(){
    if(!canvas && backend!==undefined){
      let output=document.createElement('canvas');
      let fallbackReason=reason;
      if(backend){
        try{renderer=backend.createAtlas(output);}
        catch{
          output=document.createElement('canvas');
          fallbackReason='webgpu-presentation-unavailable';
        }
      }
      const webgpu=!!renderer;
      renderer??=webglAtlas(output);
      if(!renderer)return false;
      output.className='live-lenses';output.hidden=true;
      output.setAttribute('aria-hidden','true');
      output.dataset.renderer=webgpu?'webgpu':'webgl2';
      if(fallbackReason)output.dataset.rendererReason=fallbackReason;
      canvas=output;
      update=lensTexture(renderer.upload);
      output.addEventListener('webglcontextlost',()=>{
        if(canvas===output)reset();
      },{once:true});
      group.prepend(output);
    }
    return !!canvas;
  }
  return {lenses,hide,reset,dispose,measure,
    draw(atlas:LensAtlas,camera:Camera,quality:number){
      if(!open())return;
      const output=canvas!;
      const webgpu=output.dataset.renderer==='webgpu';
      if(animated)invalidate();
      const rect=measure();
      const originX=rect.left-8,originY=rect.top-8,width=rect.width+16,height=rect.height+16;
      const dpr=Math.min(devicePixelRatio||1,2,renderer!.max/Math.max(width,height),Math.sqrt(4*1024*1024/(width*height)))*quality;
      const w=Math.max(1,Math.round(width*dpr)),h=Math.max(1,Math.round(height*dpr));
      const shape=lenses.reduce((n,lens)=>n+lens.revision,0);
      if(!output.hidden && uploaded===atlas && lastView?.x===camera.x && lastView.y===camera.y && lastView.zoom===camera.zoom &&
        shape===lastShape && originX===lastX && originY===lastY && output.width===w && output.height===h)return;
      const started=detailedRendering?performance.now():0;
      lastView={...camera};lastShape=shape;lastX=originX;lastY=originY;
      if(output.width!==w)output.width=w;
      if(output.height!==h)output.height=h;
      const patch=update!(atlas,camera,originX,originY,width,height);
      uploaded=atlas;
      const draws:LensDraw[]=[],hidden:HTMLCanvasElement[]=[];
      // Background glass is below the selected lens regardless of component mount order.
      for(const {display,values,w:lw,h:lh} of lenses){
        const host=display.parentElement;
        if(!host || !values || !host.hasAttribute('data-glass-ready')){display.hidden=false;continue;}
        const cssW=parseFloat(display.style.width),cssH=parseFloat(display.style.height);
        if(!(cssW>0 && cssH>0) || lw!==display.width || lh!==display.height){display.hidden=false;continue;}
        let box=boxes.get(host);
        if(!box){
          const pos=host===group?rect:host.getBoundingClientRect();
          box={x:pos.left+host.clientLeft,y:pos.top+host.clientTop};boxes.set(host,box);
        }
        const x=box.x+parseFloat(display.style.left),y=box.y+parseFloat(display.style.top);
        const u=patch.x+(x-originX)*patch.sx,v=patch.y+(y-originY)*patch.sy;
        const sw=cssW*patch.sx,sh=cssH*patch.sy;
        const left=Math.round((x-originX)*w/width),top=Math.round((y-originY)*h/height);
        const vw=Math.round(cssW*w/width),vh=Math.round(cssH*h/height);
        if(vw<=0 || vh<=0)continue;
        values.set([u,v+sh,sw,-sh],slots.uPaperUV*4);
        values.set([left,webgpu ? top : h-Math.round((y-originY+cssH)*h/height),lw/vw,lh/vh],slots.uPaperViewport*4);
        values[slots.uPaperLod*4]=Math.log2(cssW*patch.pixels/lw);
        const x0=Math.max(0,left),y0=Math.max(0,top);
        const x1=Math.min(w,left+vw),y1=Math.min(h,top+vh);
        if(x1<=x0 || y1<=y0)continue;
        draws.push({rect:webgpu?{x:x0,y:y0,w:x1-x0,h:y1-y0}:{x:left,y:top,w:vw,h:vh},values});
        hidden.push(display);
      }
      // Attach the compositor surface before asking it for a swap-chain texture.
      // A hidden WebGPU canvas can expose an empty first snapshot after it is revealed.
      if(draws.length)output.hidden=false;
      if(renderer!.draw(draws)){
        for(const display of hidden)display.hidden=true;
      }else hide();
      if(detailedRendering)recordRenderLayer('glass-atlas',performance.now()-started);
    },
    get visible(){return !!canvas && !canvas.hidden;}
  };
}

const groups=new Map<HTMLElement,ReturnType<typeof compositor>>();
export function setLensBackend(next:typeof backend,nextReason?:string){
  if(backend===next && reason===nextReason)return;
  for(const screen of groups.values())screen.reset();
  backend=next;reason=nextReason;
}
export function drawPaperLenses(atlas:LensAtlas,camera:Camera,quality=1){
  for(const screen of groups.values())screen.draw(atlas,camera,quality);
}
export function previewInk(area:Box){
  for(const [group,screen] of groups){
    if(!screen.visible)continue;
    const box=screen.measure();
    if(area.right>box.left-8 && area.x<box.right+8 && area.bottom>box.top-8 && area.y<box.bottom+8)screen.hide();
  }
}
export function liveLens(display:HTMLCanvasElement){
  const host=display.parentElement!,group=host.closest<HTMLElement>('.tools,.edits')!;
  if(!group)return;
  const screen=groups.get(group)??compositor(group);
  groups.set(group,screen);
  const lens:Lens={display,w:0,h:0,revision:0};
  if(host===group)screen.lenses.unshift(lens);else screen.lenses.push(lens);
  displays.set(display,lens);
  return {close(){
    displays.delete(display);screen.lenses.splice(screen.lenses.indexOf(lens),1);
    if(!screen.lenses.length){screen.dispose();groups.delete(group);}
  }};
}
