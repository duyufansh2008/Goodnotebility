import { execFileSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const dir = fileURLToPath(new URL('../src/render/', import.meta.url));
const components = fileURLToPath(new URL('../src/components/liquid-glass/', import.meta.url));
const out = join(dir,'generated');
const naga = fileURLToPath(new URL('../node_modules/naga-wasi-cli/bin/naga.mjs', import.meta.url));
const shader=(file,name)=>{
  const named=readFileSync(join(components,file),'utf8').split('const '+name+' = `',2)[1];
  if(!named)throw Error('Missing shader '+name);
  return named.split('`',1)[0];
};
const waveModel=readFileSync(join(components,'glass-wave-model.ts'),'utf8');
const numberOf=name=>{
  const value=waveModel.match(new RegExp('export const '+name+' = (\\d+)'))?.[1];
  if(!value)throw Error('Missing wave constant '+name);
  return value;
};
const wave=shader('glass-wave-renderer.ts','MAIN_FRAG')
  .replace('${LUMPS}',numberOf('LUMPS'))
  .replace('${LUMPS}',numberOf('LUMPS'))
  .replace('${COVER_ZONE.toFixed(1)}',numberOf('COVER_ZONE')+'.0')
  .replace('uPx.y - gl_FragCoord.y','gl_FragCoord.y')
  .replace('side(sampler2D a, sampler2D b, sampler2D c,','side(texture2D a, texture2D b, texture2D c,')
  .replace(/textureLod\(([abc]), uv/g,'textureLod(sampler2D($1,glassSampler), uv')
  .replace(/side\(u([CR])0, u\1[12], u\1[12],/g,(_,side)=>'side(texu'+side+'0, texu'+side+'1, texu'+side+'2,');
const glass=readFileSync(join(dir,'glass.frag'),'utf8');
const slider=readFileSync(join(dir,'slider.frag'),'utf8');
const sources={
  glass, 'paper-lens':glass, slider,
  gather:shader('glass-gather.ts','FRAGMENT').replace('in vec2 vUV;','uniform vec2 uTarget;\n#define vUV (gl_FragCoord.xy / uTarget)'),
  wave,
  'wave-blur':shader('glass-wave-renderer.ts','BLUR_FRAG').replace('in vec2 vUv;','layout(location=0) in vec2 vUv;'),
  'wave-copy':shader('glass-wave-renderer.ts','COPY_FRAG').replace('in vec2 vUv;','layout(location=0) in vec2 vUv;'),
};
for(const [name,source] of Object.entries(sources)){
  const uniforms={}, types={}, bindings=[];
  let slot=0;
  const glsl=source
    .replace('#version 300 es',name==='paper-lens'?'#version 450\n#define PAPER_LENS':'#version 450')
    .replace(/^precision highp (?:float|int|sampler2D);/gm,'')
    .replace(/layout\( std140 \) uniform Lens \{([^}]+)\};/,(_,fields)=>fields.trim().split('\n').map(line=>'uniform '+line.trim()).join('\n'))
    .replace('in vec2 vUv;','#define vUv vec2(gl_FragCoord.x / uSize.x, 1.0 - gl_FragCoord.y / uSize.y)')
    .replace('layout(location=0) #define vUv vec2(gl_FragCoord.x / uSize.x, 1.0 - gl_FragCoord.y / uSize.y)','layout(location=0) in vec2 vUv;')
    .replace(/^[ \t]*uniform (\w+)[ \t]+([^;]+);/gm,(_,type,list)=>list.split(', ').map(decl=>{
      const [,key,count]=/^(\w+)(?:\[(\d+)\])?$/.exec(decl);
      if(type==='sampler2D'){
        bindings.push(key);
        return 'layout(set=0,binding='+(1+bindings.length)+') uniform texture2D tex'+key+';\n#define '+key+' sampler2D(tex'+key+', glassSampler)';
      }
      const mask={float:'.x',int:'.x',vec2:'.xy',vec3:'.xyz',vec4:''}[type];
      if(mask===undefined)throw Error('Unexpected uniform '+type);
      types[key]=type;
      const first=slot;
      for(let i=0;i<Number(count||1);i++)uniforms[count?key+'['+i+']':key]=slot++;
      if(count)return '';
      const read='params.slot['+first+']'+mask;
      return '#define '+key+' '+(type==='int'?'int('+read+')':read);
    }).join('\n'))
    .replace(/\b(u\w+)\[([^\]]+)\]/g,(match,key,index)=>{
      const first=uniforms[key+'[0]'];
      if(first===undefined)return match;
      const read='params.slot['+first+' + '+index+']';
      return read+({float:'.x',vec2:'.xy',vec3:'.xyz',vec4:''}[types[key]]??'');
    })
    .replace(/^(#define (u\w+) )(?!params\.)/gm,(line,head,key)=>{
      if(name!=='paper-lens' || bindings.includes(key))return line;
      return '#undef '+key+'\n'+head;
    })
    .replace('out vec4 outColor;','layout(location=0) out vec4 outColor;')
    .replaceAll('gl_FragCoord.xy',name==='glass'?'vec2(gl_FragCoord.x, uFrostPass.x == 1.0 ? gl_FragCoord.y : uSize.y - gl_FragCoord.y)':'gl_FragCoord.xy')
    .replace('#define FRAGMENT_PX ((gl_FragCoord.xy - uPaperViewport.xy) * uPaperViewport.zw)',
      '#define FRAGMENT_PX vec2((gl_FragCoord.x - uPaperViewport.x)*uPaperViewport.z, uSize.y - (gl_FragCoord.y - uPaperViewport.y)*uPaperViewport.w)')
    .replace('#version 450','#version 450\nlayout(set=0,binding=0,std140) uniform Params { vec4 slot['+slot+']; } params;\nlayout(set=0,binding=1) uniform sampler glassSampler;');
  const temp=mkdtempSync(join(tmpdir(),'miles-glass-'));
  try{
    writeFileSync(join(temp,'glass.frag'),glsl);
    execFileSync('node',['--no-warnings',naga,'--input-kind','glsl','--shader-stage','frag','glass.frag','glass.wgsl'],{cwd:temp,stdio:'inherit'});
    mkdirSync(out,{recursive:true});
    const output=readFileSync(join(temp,'glass.wgsl'),'utf8');
    writeFileSync(join(out,name+'.wgsl'),['glass','slider'].includes(name)?output:output.replace(/[ \t]+$/gm,''));
    if(name!=='paper-lens')writeFileSync(join(out,name==='glass'?'layout.json':name+'-layout.json'),JSON.stringify({uniforms,bindings}));
  }finally{rmSync(temp,{recursive:true,force:true});}
}
