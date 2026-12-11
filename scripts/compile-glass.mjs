import { execFileSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const dir = fileURLToPath(new URL('../src/render/', import.meta.url));
const out = join(dir, 'generated');
for (const name of ['glass','slider']) {
  const uniforms = {};
  const bindings = [];
  let slot = 0;
  const glsl = readFileSync(join(dir, name + '.frag'), 'utf8')
    .replace('#version 300 es', '#version 450')
    .replace(/^precision highp (?:float|int|sampler2D);/gm, '')
    .replace(/layout\( std140 \) uniform Lens \{([^}]+)\};/, (_, fields) => fields.trim().split('\n').map(line => 'uniform ' + line.trim()).join('\n'))
    .replace('in vec2 vUv;', '#define vUv vec2(gl_FragCoord.x / uSize.x, 1.0 - gl_FragCoord.y / uSize.y)')
    .replace(/^uniform (\w+) ([^;]+);/gm, (_, type, list) => list.split(', ').map(decl => {
      const [, name, count] = /^(\w+)(?:\[(\d+)\])?$/.exec(decl);
      if (type === 'sampler2D') {
        bindings.push(name);
        return `layout(set=0,binding=${1 + bindings.length}) uniform texture2D tex${name};\n#define ${name} sampler2D(tex${name}, glassSampler)`;
      }
      const first = slot;
      for (let i = 0; i < Number(count || 1); ++i) uniforms[count ? `${name}[${i}]` : name] = slot++;
      if (count) return ''; // Array lookups are expanded below, including their dynamic index.
      const mask = {float: '.x', vec2: '.xy', vec3: '.xyz', vec4: ''}[type];
      if (mask === undefined) throw Error('Unexpected glass uniform ' + type);
      return `#define ${name} params.slot[${first}]${mask}`;
    }).join('\n'))
    .replace(/\b(u\w+)\[([^\]]+)\]/g, (match, name, index) => {
      const first = uniforms[name + '[0]'];
      return first === undefined ? match : `params.slot[${first} + ${index}]`;
    })
    .replace('out vec4 outColor;', 'layout(location=0) out vec4 outColor;')
    // WebGPU fragment positions start at the top. The optics and uploaded textures use GL coordinates.
    .replaceAll('gl_FragCoord.xy', 'vec2(gl_FragCoord.x, uFrostPass.x == 1.0 ? gl_FragCoord.y : uSize.y - gl_FragCoord.y)')
    .replace('#version 450', `#version 450\nlayout(set=0,binding=0,std140) uniform Params { vec4 slot[${slot}]; } params;\nlayout(set=0,binding=1) uniform sampler glassSampler;`);
  const temp = mkdtempSync(join(tmpdir(), 'miles-glass-'));
  try {
    writeFileSync(join(temp, 'glass.frag'), glsl);
    const naga = fileURLToPath(new URL('../node_modules/naga-wasi-cli/bin/naga.mjs', import.meta.url));
    execFileSync('node', ['--no-warnings', naga, '--input-kind', 'glsl', '--shader-stage', 'frag', 'glass.frag', 'glass.wgsl'], { cwd: temp, stdio: 'inherit' });
    mkdirSync(out, { recursive: true });
    writeFileSync(join(out, name + '.wgsl'), readFileSync(join(temp, 'glass.wgsl')));
    writeFileSync(join(out, name === 'glass' ? 'layout.json' : 'slider-layout.json'), JSON.stringify({ uniforms, bindings }));
  } finally {
    rmSync(temp, { recursive: true, force: true });
  }
}
