import FRAGMENT from './glass.frag?raw';
// WebGL2 backend adapted from the MIT-licensed Liquid Glass engine.
import type { GlassFrame, GlassImages, Rect } from './frame';

const VERTEX = `#version 300 es
in vec2 a;
void main() { gl_Position = vec4(a, 0.0, 1.0); }
`

const MIX = `#version 300 es
precision highp float;
uniform sampler2D uWas, uNext;
uniform vec4 uMix;
out vec4 o;
void main() {
  vec2 st = gl_FragCoord.xy / vec2(textureSize(uNext, 0)) + uMix.xy;
  o = mix(textureLod(uWas, st, 0.0), texelFetch(uNext, ivec2(gl_FragCoord.xy), 0), uMix.z);
}
`

export function openWebGL2(onLost: () => void) {
  const glCanvas = document.createElement('canvas')
  const context = glCanvas.getContext('webgl2', { alpha: true, premultipliedAlpha: true, antialias: false })
  if (!context) return null
  const gl=context
  const compile = (type: number, src: string) => {
    const s = gl.createShader(type)
    if (!s) return null
    gl.shaderSource(s, src)
    gl.compileShader(s)
    return s
  }
  const vs = compile(gl.VERTEX_SHADER, VERTEX)
  const fs = compile(gl.FRAGMENT_SHADER, FRAGMENT)
  const program = gl.createProgram()
  if (!vs || !fs || !program) return null
  gl.attachShader(program, vs)
  gl.attachShader(program, fs)
  gl.linkProgram(program)
  // A shader's own status is asked for only when linking fails: every such question waits for
  // the GPU, and a program that linked has answered it.
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
    for (const s of [vs, fs]) if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) console.warn('[liquid-glass] shader failed to compile', gl.getShaderInfoLog(s))
    return null
  }
  gl.useProgram(program)
  gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer())
  gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW)
  const attr = gl.getAttribLocation(program, 'a')
  gl.enableVertexAttribArray(attr)
  gl.vertexAttribPointer(attr, 2, gl.FLOAT, false, 0, 0)

  const layer = () => {
    const canvas = document.createElement('canvas')
    return { canvas, ctx: canvas.getContext('2d') }
  }
  const filters = (mipmapped: boolean) => {
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, mipmapped ? gl.LINEAR_MIPMAP_LINEAR : gl.LINEAR)
  }
  const texture = (mipmapped: boolean) => {
    const tex = gl.createTexture()
    gl.bindTexture(gl.TEXTURE_2D, tex)
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array(4))
    filters(mipmapped)
    if (mipmapped) gl.generateMipmap(gl.TEXTURE_2D)
    return tex
  }
  /** A picture on the GPU, and the size its storage was made for (0 = none yet). */
  type Picture = { tex: WebGLTexture | null; w: number; h: number }
  /** The part to upload, copied out of its canvas pixel for pixel (see `upload`). */
  const strip = layer()
  /**
   * Puts a canvas into a picture, on the texture unit that is active. Its storage is made once
   * for a size (with every mip level, where the picture is seen blurred) and a canvas of that size
   * is then written into it in place: asking for a new image on every upload makes the GPU give
   * the texture new storage each time.
   * With `part`, only that part of the canvas is written, once the storage is there: the part it
   * wrote is returned, null for all of it. (The part is copied into a canvas of its own size and
   * that one is uploaded: browsers do not agree on which part of a canvas a sub-rectangle upload
   * takes once it is flipped, as these are.)
   */
  const upload = (to: Picture, from: HTMLCanvasElement, mipmapped: boolean, part?: Rect | null): Rect | null => {
    const w = from.width
    const h = from.height
    if (!to.tex || to.w !== w || to.h !== h) {
      if (to.tex) gl.deleteTexture(to.tex)
      to.tex = gl.createTexture()
      gl.bindTexture(gl.TEXTURE_2D, to.tex)
      filters(mipmapped)
      gl.texStorage2D(gl.TEXTURE_2D, mipmapped ? Math.floor(Math.log2(Math.max(w, h))) + 1 : 1, gl.RGBA8, w, h)
      to.w = w
      to.h = h
      part = null
    } else gl.bindTexture(gl.TEXTURE_2D, to.tex)
    if (part && strip.ctx) {
      // The canvas it is copied into only grows (a canvas given a new size is made anew): a part
      // smaller than it is widened to its size, more of the picture and never less.
      const sw = Math.min(w, Math.max(strip.canvas.width, part.w))
      const sh = Math.min(h, Math.max(strip.canvas.height, part.h))
      if (strip.canvas.width !== sw || strip.canvas.height !== sh) {
        strip.canvas.width = sw
        strip.canvas.height = sh
      }
      part = { x: Math.min(part.x, w - sw), y: Math.min(part.y, h - sh), w: sw, h: sh }
      const c = strip.ctx
      c.globalCompositeOperation = 'copy'
      c.imageSmoothingEnabled = false
      c.drawImage(from, part.x, part.y, part.w, part.h, 0, 0, part.w, part.h)
      // Flipped, the part's bottom row lands as many rows up as there are beneath it.
      gl.texSubImage2D(gl.TEXTURE_2D, 0, part.x, h - part.y - part.h, gl.RGBA, gl.UNSIGNED_BYTE, strip.canvas)
    } else {
      part = null
      gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, gl.RGBA, gl.UNSIGNED_BYTE, from)
    }
    if (mipmapped) gl.generateMipmap(gl.TEXTURE_2D)
    return part ?? null
  }
  // What a lens without layers samples (and ignores): a texture unit is never left empty.
  const blank = { back: texture(true), front: texture(false) }
  // (The frost's picture has a texture unit of its own, never left empty either.)
  gl.activeTexture(gl.TEXTURE3)
  gl.bindTexture(gl.TEXTURE_2D, blank.front)
  gl.activeTexture(gl.TEXTURE0)
  gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, true)
  gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, true)
  gl.uniform1i(gl.getUniformLocation(program, 'uBack'), 0)
  gl.uniform1i(gl.getUniformLocation(program, 'uFront'), 1)
  gl.uniform1i(gl.getUniformLocation(program, 'uAround'), 2)
  gl.uniform1i(gl.getUniformLocation(program, 'uFrostPic'), 3)
  const frostPassAt = gl.getUniformLocation(program, 'uFrostPass')
  /** What uFrostPass.x holds now. */
  let frostPassHeld = 0
  const frostPic = { tex: null as WebGLTexture | null, fbo: null as WebGLFramebuffer | null, w: 0, h: 0, broken: false }
  /** Makes room in the frost's picture for w × h texels (it only grows). False where this GPU cannot draw into it. */
  const frostRoom = (w: number, h: number) => {
    if (frostPic.broken) return false
    if (frostPic.tex && frostPic.w >= w && frostPic.h >= h) return true
    const tw = Math.max(frostPic.w, w)
    const th = Math.max(frostPic.h, h)
    if (frostPic.tex) gl.deleteTexture(frostPic.tex)
    frostPic.tex = gl.createTexture()
    gl.activeTexture(gl.TEXTURE3)
    gl.bindTexture(gl.TEXTURE_2D, frostPic.tex)
    filters(false)
    gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA8, tw, th)
    frostPic.fbo ??= gl.createFramebuffer()
    gl.bindFramebuffer(gl.FRAMEBUFFER, frostPic.fbo)
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, frostPic.tex, 0)
    // Asked once for each size the picture grows to: the answer waits for the GPU.
    frostPic.broken = gl.checkFramebufferStatus(gl.FRAMEBUFFER) !== gl.FRAMEBUFFER_COMPLETE
    gl.bindFramebuffer(gl.FRAMEBUFFER, null)
    frostPic.w = tw
    frostPic.h = th
    return !frostPic.broken
  }
  const locations = new Map<string, WebGLUniformLocation | null>()
  const u = (name: string) => {
    if (!locations.has(name)) locations.set(name, gl.getUniformLocation(program, name))
    return locations.get(name) ?? null
  }
  const held = new Map<string, [number, number, number, number]>()
  const send = (names: string[], sizes: number[], sent: number[]) => {
    for (let i = 0; i < names.length; i++) {
      const at = i * 4
      const a = sent[at]
      const b = sent[at + 1]
      const c = sent[at + 2]
      const d = sent[at + 3]
      let h = held.get(names[i])
      if (h && h[0] === a && h[1] === b && h[2] === c && h[3] === d) continue
      if (!h) held.set(names[i], (h = [a, b, c, d]))
      else [h[0], h[1], h[2], h[3]] = [a, b, c, d]
      const to = u(names[i])
      if (sizes[i] === 1) gl.uniform1f(to, a)
      else if (sizes[i] === 2) gl.uniform2f(to, a, b)
      else if (sizes[i] === 3) gl.uniform3f(to, a, b, c)
      else gl.uniform4f(to, a, b, c, d)
    }
  }

  let mixer: { program: WebGLProgram; at: WebGLUniformLocation | null; fbo: WebGLFramebuffer; sure: boolean } | null | undefined
  const mixerOf = () => {
    if (mixer !== undefined) return mixer
    mixer = null
    const shader = compile(gl.FRAGMENT_SHADER, MIX)
    const mixing = gl.createProgram()
    const fbo = gl.createFramebuffer()
    if (!shader || !mixing || !fbo) return null
    gl.attachShader(mixing, vs)
    gl.attachShader(mixing, shader)
    // The one triangle both programs draw is read from the same place.
    gl.bindAttribLocation(mixing, attr, 'a')
    gl.linkProgram(mixing)
    if (!gl.getProgramParameter(mixing, gl.LINK_STATUS)) return null
    gl.useProgram(mixing)
    gl.uniform1i(gl.getUniformLocation(mixing, 'uWas'), 4)
    gl.uniform1i(gl.getUniformLocation(mixing, 'uNext'), 5)
    gl.useProgram(program)
    return (mixer = { program: mixing, at: gl.getUniformLocation(mixing, 'uMix'), fbo, sure: false })
  }
  function bind(unit:number,value:Picture, fallback=blank.back){
    gl.activeTexture(unit);
    gl.bindTexture(gl.TEXTURE_2D,value.tex ?? fallback);
  }
  function mirror(target:Picture,previous:Picture,next:Picture,dx:number,dy:number,share:number,w:number,h:number){
    const m=mixerOf();
    if(!m)return false;
    bind(gl.TEXTURE4,previous);bind(gl.TEXTURE5,next);
    gl.activeTexture(gl.TEXTURE2);
    if(!target.tex || target.w!==w || target.h!==h){
      if(target.tex)gl.deleteTexture(target.tex);
      target.tex=gl.createTexture();target.w=w;target.h=h;
      gl.bindTexture(gl.TEXTURE_2D,target.tex);filters(true);
      gl.texStorage2D(gl.TEXTURE_2D,Math.floor(Math.log2(Math.max(w,h)))+1,gl.RGBA8,w,h);
    }else gl.bindTexture(gl.TEXTURE_2D,target.tex);
    gl.bindFramebuffer(gl.FRAMEBUFFER,m.fbo);
    gl.framebufferTexture2D(gl.FRAMEBUFFER,gl.COLOR_ATTACHMENT0,gl.TEXTURE_2D,target.tex,0);
    if(!m.sure){
      m.sure=true;
      if(gl.checkFramebufferStatus(gl.FRAMEBUFFER)!==gl.FRAMEBUFFER_COMPLETE){
        gl.bindFramebuffer(gl.FRAMEBUFFER,null);
        return false;
      }
    }
    gl.viewport(0,0,w,h);
    gl.useProgram(m.program);gl.uniform4f(m.at,dx,dy,share,0);gl.drawArrays(gl.TRIANGLES,0,3);
    gl.bindFramebuffer(gl.FRAMEBUFFER,null);gl.useProgram(program);
    gl.generateMipmap(gl.TEXTURE_2D);
    return true;
  }

  const pictures = new Map<number, Record<keyof GlassImages<unknown> | 'was' | 'next', Picture>>();
  glCanvas.addEventListener('webglcontextlost', onLost);
  function picture(): Picture { return { tex: null, w: 0, h: 0 }; }
  const draw = (frame: GlassFrame, ctx: CanvasRenderingContext2D, images: GlassImages<HTMLCanvasElement>,
    names: string[], sizes: number[], sent: number[]) => {
    const {id,front:fronted,around:mirrors,frost:texel,clip:only,part,reflection}=frame;
    const devW = ctx.canvas.width, devH = ctx.canvas.height;
    let textures = pictures.get(id);
    if (!textures) pictures.set(id, textures = { back: picture(), front: picture(), around: picture(), was:picture(), next:picture() });
    let heldPart = part;
    // The shared GL canvas only grows; each view is drawn into its bottom-left corner.
    if (glCanvas.width < devW || glCanvas.height < devH) {
      glCanvas.width = Math.max(glCanvas.width, devW)
      glCanvas.height = Math.max(glCanvas.height, devH)
    }
    gl.viewport(0, 0, devW, devH)
    // What lies beneath, what rides on top and what surrounds the glass: the pictures taken on
    // this frame are uploaded, the others are the ones this view already has.
    gl.activeTexture(gl.TEXTURE0)
    if (images.back) heldPart = upload(textures.back, images.back, true, part)
    else gl.bindTexture(gl.TEXTURE_2D, textures.back.tex ?? blank.back)
    gl.activeTexture(gl.TEXTURE1)
    if (images.front) upload(textures.front, images.front, false)
    else gl.bindTexture(gl.TEXTURE_2D, (fronted && textures.front.tex) || blank.front)
    gl.activeTexture(gl.TEXTURE2);
    if(reflection?.settled) [textures.around,textures.next]=[textures.next,textures.around];
    if(images.around){
      if(reflection?.begun)[textures.around,textures.was]=[textures.was,textures.around];
      upload(reflection?.blend ? textures.next : textures.around,images.around,true);
    }
    if(reflection?.blend){
      const {dx,dy,share}=reflection.blend;
      if(share>=1 || !mirror(textures.around,textures.was,textures.next,dx,dy,share,textures.next.w,textures.next.h))
        [textures.around,textures.next]=[textures.next,textures.around];
    }
    gl.viewport(0,0,devW,devH);
    gl.activeTexture(gl.TEXTURE2);
    gl.bindTexture(gl.TEXTURE_2D,(mirrors && textures.around.tex)||blank.back);
    send(names, sizes, sent)
    // The frost's own pass (FROST_PASS): on large, softly frosted glass the frost is drawn first,
    // into a smaller picture that the glass then reads.
    const fw = texel >= 2 ? Math.ceil(devW / texel) + 1 : 0
    const fh = texel >= 2 ? Math.ceil(devH / texel) + 1 : 0
    if (texel >= 2 && frostRoom(fw, fh)) {
      const sx = 1 / (texel * frostPic.w)
      const sy = 1 / (texel * frostPic.h)
      // The picture is not bound while it is drawn into.
      gl.activeTexture(gl.TEXTURE3)
      gl.bindTexture(gl.TEXTURE_2D, blank.front)
      gl.bindFramebuffer(gl.FRAMEBUFFER, frostPic.fbo)
      // Nothing of what it held is kept: a GPU that draws in tiles need not load it back.
      gl.invalidateFramebuffer(gl.FRAMEBUFFER, [gl.COLOR_ATTACHMENT0])
      gl.viewport(0, 0, fw, fh)
      gl.uniform4f(frostPassAt, 1, texel, sx, sy)
      gl.drawArrays(gl.TRIANGLES, 0, 3)
      gl.bindFramebuffer(gl.FRAMEBUFFER, null)
      gl.viewport(0, 0, devW, devH)
      gl.bindTexture(gl.TEXTURE_2D, frostPic.tex)
      gl.uniform4f(frostPassAt, 2, texel, sx, sy)
      frostPassHeld = 2
    } else if (frostPassHeld) {
      gl.uniform4f(frostPassAt, 0, 1, 0, 0)
      frostPassHeld = 0
    }
    // Only where this frame is anything but empty (see `shownOf`): the rest of the canvas is cleared.
    if (only) {
      gl.enable(gl.SCISSOR_TEST)
      gl.scissor(only.x, devH - only.y - only.h, only.w, only.h)
    }
    gl.drawArrays(gl.TRIANGLES, 0, 3)
    ctx.clearRect(0, 0, devW, devH)
    if (only) {
      gl.disable(gl.SCISSOR_TEST)
      ctx.drawImage(glCanvas, only.x, glCanvas.height - devH + only.y, only.w, only.h, only.x, only.y, only.w, only.h)
    } else ctx.drawImage(glCanvas, 0, glCanvas.height - devH, devW, devH, 0, 0, devW, devH)
    return heldPart;
  };
  const remove = (id: number) => {
    const textures = pictures.get(id);
    if (textures) for (const picture of Object.values(textures)) gl.deleteTexture(picture.tex);
    pictures.delete(id);
  };
  const close=()=>{
    glCanvas.removeEventListener('webglcontextlost',onLost);
    for(const id of pictures.keys())remove(id);
    gl.getExtension('WEBGL_lose_context')?.loseContext();
  };
  return { draw, remove, close };
}
