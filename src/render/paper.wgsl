// Tile positions are rounded to the same device pixels as the Canvas 2D reference.
struct Vertex { @builtin(position) pos: vec4f, @location(0) uv: vec2f }
@vertex fn tileVertex(@builtin(vertex_index) index:u32, @location(0) rect:vec4f) -> Vertex {
  let uv = array<vec2f, 4>(vec2f(0,0), vec2f(1,0), vec2f(0,1), vec2f(1,1))[index];
  return Vertex(vec4f(rect.xy + uv * rect.zw, 0, 1), uv);
}
@group(0) @binding(0) var linearSampler:sampler;
@group(0) @binding(1) var tile:texture_2d<f32>;
@fragment fn tilePixel(in:Vertex) -> @location(0) vec4f {
  return textureSample(tile, linearSampler, in.uv);
}

@vertex fn screenVertex(@builtin(vertex_index) i:u32) -> @builtin(position) vec4f {
  return vec4f(vec2f(f32((i<<1u)&2u), f32(i&2u))*2-1, 0, 1);
}
@group(0) @binding(2) var base:texture_2d<f32>;
@group(0) @binding(3) var mask:texture_2d<f32>;
@group(0) @binding(4) var<uniform> tool:u32;
@fragment fn inkPixel(@builtin(position) point:vec4f) -> @location(0) vec4f {
  let p = vec2i(point.xy);
  let dst = textureLoad(base, p, 0);
  if (tool == 0u) { return dst; }
  let ink = textureLoad(mask, p, 0);
  if (tool == 3u) { return dst * (1 - ink.a); }
  if (tool == 2u) {
    let src = ink * 0.46;
    return vec4f(src.rgb*(1-dst.a) + dst.rgb*(1-src.a) + src.rgb*dst.rgb, src.a + dst.a*(1-src.a));
  }
  return ink + dst * (1 - ink.a);
}
