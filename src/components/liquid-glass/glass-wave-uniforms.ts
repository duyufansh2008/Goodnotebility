// Shared WebGL and WebGPU uniforms adapted from Distortion Waves by Jakub Antalik.
// MIT License. Copyright (c) 2026 Jakub Antalik.
// Permission is hereby granted, free of charge, to any person obtaining a copy of this software and
// associated documentation files (the "Software"), to deal in the Software without restriction,
// including without limitation the rights to use, copy, modify, merge, publish, distribute,
// sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions: The above copyright notice and this
// permission notice shall be included in all copies or substantial portions of the Software.
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT
// NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
// NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
// DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

import {oklab, type Front, type WaveStyle} from './glass-wave-model'
import type {FrameOptions} from './glass-wave-renderer'

/** Near copy's blur radius, pt, as the SwiftUI stage's. */
export const NEAR = 7

export function waveUniforms(){
  const field=new Float32Array(19),pal=new Float32Array(27),ahead=new Float32Array(3),behind=new Float32Array(3);
  let palKey:unknown;
  return (set:(name:string,...values:number[])=>void,array:(name:string,values:Float32Array,width:number)=>void,
    front:Front|null, style:WaveStyle,lumps:Float32Array,options:FrameOptions,alpha:boolean,content:boolean,same:boolean)=>{
    const live = !!front
    set('uLive', live ? 1 : 0)
    if (!front) {
      set('uRevealed', 0)
      return
    }
    const gain = content ? Math.min(Math.max(options.gain ?? 1, 0), 1) : 0
    const energy = front.energy * gain
    const gravity = front.gravity * gain
    const f=field
    f[0] = front.ox
    f[1] = front.oy
    f[2] = front.spine
    f[3] = front.radius
    f[4] = front.squash
    f[5] = front.time
    f[6] = energy
    f[7] = front.swell
    f[8] = front.width
    f[9] = front.height
    f[10] = gravity
    f[11] = front.glow
    f[12] = front.clearRadius
    f[13] = front.rim
    f[14] = front.tilt
    f[15] = front.ring ? 1 : 0
    f[16] = front.hold
    f[17] = front.launched ? 1 : 0
    f[18] = front.hairClearRadius
    array('uF', f, 1)
    const acting = energy > 0
    set('uContent', front.hasCleared ? 0 : 1)
    set('uRevealed', front.launched ? 1 : 0)
    set('uLens', acting || gravity > 0 ? 1 : 0)
    set('uSame', options.same || same ? 1 : 0)
    set('uRound', options.round ? 1 : 0)
    set('uFloor', Math.min(Math.max(options.floor ?? (alpha ? 0 : 1), 0), 1))
    set('uRelease', Math.max(options.release ?? 0, 0))
    set('uAmplitude', style.amplitude)
    set('uLensWidth', style.lensWidth)
    set('uAberration', style.aberration)
    set('uBlur', acting ? Math.max(style.blur, NEAR) : 0)
    set('uBlurAhead', style.blurAhead)
    set('uBlurBehind', style.blurBehind)
    set('uNear', NEAR)
    const colors = Math.min(style.palette.colors.length, 9)
    if (palKey !== style.palette) {
      palKey = style.palette
      for (let i = 0; i < colors; i++) pal.set(oklab(style.palette.colors[i]), i * 3)
      ahead.set(oklab(style.palette.ahead))
      behind.set(oklab(style.palette.behind))
    }
    array('uPal', pal, 3)
    set('uPalCount', Math.max(colors, 1))
    array('uAhead', ahead, 3)
    array('uBehind', behind, 3)
    set('uLead', style.lead)
    set('uTail', style.tail)
    set('uStrength', style.strength)
    set('uRimWidth', style.rimWidth)
    set('uRimSoftness', style.rimSoftness)
    set('uCorner', style.cornerRadius)
    set('uUneven', style.rimUnevenness)
    set('uPulse', style.rimPulse)
    set('uHairW', style.hairlineWidth)
    set('uHairO', style.hairlineOpacity)
    set('uHairWhite', style.hairlineWhite)
    array('uLumps', lumps, 3)

  };
}
