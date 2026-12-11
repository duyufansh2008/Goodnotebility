// Tile positions are rounded to the same device pixels as the Canvas 2D reference.
struct Vertex { @builtin(position) pos: vec4f, @location(0) uv: vec2f }
@vertex fn tileVertex(@builtin(vertex_index) index:u32, @location(0) rect:vec4f) -> Vertex {
  let uv = array<vec2f, 4>(vec2f(0,0), vec2f(1,0), vec2f(0,1), vec2f(1,1))[index];
  return Vertex(vec4f(rect.xy + uv * rect.zw, 0, 1), uv);
}
@group(0) @binding(1) var tile:texture_2d<f32>;
fn premultiply(color:vec4f) -> vec4f { return vec4f(color.rgb * color.a, color.a); }
fn texel(p:vec2i, hi:vec2i) -> vec4f { return premultiply(textureLoad(tile, clamp(p,vec2i(0),hi),0)); }
@fragment fn tilePixel(in:Vertex) -> @location(0) vec4f {
  let size = vec2i(textureDimensions(tile));
  let pos = in.uv * vec2f(size) - 0.5;
  let p = vec2i(floor(pos));
  let f = fract(pos);
  let hi = size - 1;
  return mix(mix(texel(p,hi), texel(p+vec2i(1,0),hi), f.x),
             mix(texel(p+vec2i(0,1),hi), texel(p+vec2i(1,1),hi), f.x), f.y);
}

@vertex fn screenVertex(@builtin(vertex_index) i:u32) -> @builtin(position) vec4f {
  return vec4f(vec2f(f32((i<<1u)&2u), f32(i&2u))*2-1, 0, 1);
}
@group(0) @binding(2) var base:texture_2d<f32>;
@group(0) @binding(3) var mask:texture_2d<f32>;
struct Settings {
  screen:vec4f, color:vec4f, paper:vec4f, shape:vec4f, rotation:vec4f
}
@group(0) @binding(4) var<uniform> u:Settings;
@group(0) @binding(5) var tip:texture_2d<f32>;
@group(0) @binding(6) var grain:texture_2d<f32>;
@group(0) @binding(7) var repeatSampler:sampler;
struct Contact {
  @builtin(position) pos:vec4f,
  @location(0) ellipse:vec4f, @location(1) angle:vec4f,
  @location(2) edge1:vec4f, @location(3) edge2:vec4f
}
@vertex fn contactVertex(@builtin(vertex_index) i:u32,@location(0) rect:vec4f,@location(1) ellipse:vec4f,
    @location(2) angle:vec4f,@location(3) edge1:vec4f,@location(4) edge2:vec4f) -> Contact {
  let corner=vec2f(f32(i&1u),f32(i>>1u));
  let p=mix(rect.xy,rect.zw,corner)/u.screen.xy;
  return Contact(vec4f(p*vec2f(2,-2)+vec2f(-1,1),0,1),ellipse,angle,edge1,edge2);
}
fn edge(a:vec2f,b:vec2f,p:vec2f)->f32 {
  let v=b-a;
  return dot(vec2f(-v.y,v.x),p-a)/max(length(v),0.00001);
}
fn local(p:vec2f,rotation:vec2f)->vec2f {
  return vec2f(dot(p,rotation),dot(p,vec2f(-rotation.y,rotation.x)));
}
@fragment fn contactPixel(in:Contact)->@location(0) vec4f {
  let radii=max(in.ellipse.zw,vec2f(.00001));
  let q=local(in.pos.xy-in.ellipse.xy,in.angle.xy)/radii;
  let l=length(q);
  var inside=(1-l)/max(length(q/radii)/max(l,.00001),.00001);
  if(in.angle.z>0.5){
    let a=in.edge1.xy;let b=in.edge1.zw;let c=in.edge2.xy;let d=in.edge2.zw;
    let join=min(min(edge(a,b,in.pos.xy),edge(b,c,in.pos.xy)),min(edge(c,d,in.pos.xy),edge(d,a,in.pos.xy)));
    inside=max(inside,join);
  }
  return vec4f(clamp(inside+.5,0,1));
}
@fragment fn inkPixel(@builtin(position) fragmentPosition:vec4f) -> @location(0) vec4f {
  let point=fragmentPosition.xy+u.paper.zw;
  let p=vec2i(point.xy);let dst=textureLoad(base,p,0);
  let tool=u32(u.screen.w);
  if(tool==0u){return dst;}
  var coverage=max(textureLoad(mask,p,0).r,textureLoad(tip,p,0).r);
  if(u.rotation.w>0){
    let q=local(point.xy-u.shape.xy,u.rotation.xy);var distance=0.0;
    if(u.rotation.w==1){distance=length(q-vec2f(clamp(q.x,-u.shape.z,u.shape.z),0));}
    else if(u.rotation.w==2){distance=abs(length(q)-u.shape.z);}
    else {let d=abs(q)-u.shape.zw;distance=abs(length(max(d,vec2f(0)))+min(max(d.x,d.y),0));}
    coverage=clamp(u.rotation.z+.5-distance,0,1);
  }
  if(tool==3u){return dst*(1-coverage);}
  if(tool==2u){
    let a=coverage*.46;let src=u.color.rgb*a;
    return vec4f(src*(1-dst.a)+dst.rgb*(1-a)+src*dst.rgb,a+dst.a*(1-a));
  }
  let uv=(point.xy/u.screen.z+u.paper.xy)/32;
  let rgb=textureSampleLevel(grain,repeatSampler,uv,0).rgb;
  return vec4f(rgb*coverage,coverage)+dst*(1-coverage);
}
