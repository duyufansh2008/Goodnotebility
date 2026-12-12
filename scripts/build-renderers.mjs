import {execFileSync} from 'node:child_process';
import {cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {dirname, resolve} from 'node:path';
import {baselineRevision} from '../src/render/preferences.mjs';
import {tracePreviousGPU,tracePreviousRenderer} from './trace-previous-renderer.mjs';

const staging=mkdtempSync(resolve(tmpdir(),'write-renderers-'));
const git=(...args)=>execFileSync('git',args,{maxBuffer:8*1024*1024});
const vite=resolve('node_modules/vite/bin/vite.js');
try {
  const files=['index.html','word.html','package.json','tsconfig.json','vite.config.mjs','public','src','scripts'];
  for (const path of files) cpSync(path,resolve(staging,path),{recursive:true});
  symlinkSync(resolve('node_modules'),resolve(staging,'node_modules'),'dir');
  const rendering=['src/canvas.ts','src/glass.ts','src/scene.ts','src/write.css','src/Login.tsx',
    'src/render','src/components/liquid-glass','src/vendor/liquid-glass/controls/glass/runtime.ts'];
  const paths=git('ls-tree','-r','--name-only',baselineRevision,'--',...rendering).toString().trim().split('\n');
  for (const path of paths) {
    if(path==='src/render/navigation-paper.ts')continue;
    const file=resolve(staging,path);
    let value=git('show',baselineRevision+':'+path);
    if(path==='src/scene.ts')value=value.toString()
      .replace('import { drawStroke','import { comparePaint, paintOrder, drawStroke')
      .replace('stroke.id.localeCompare(this.latestId)','paintOrder(stroke).localeCompare(this.latestId)')
      .replace('this.latestId=stroke.id','this.latestId=paintOrder(stroke)')
      .replace('a.stroke.id.localeCompare(b.stroke.id)','comparePaint(a.stroke,b.stroke)');
    if(path==='src/glass.ts'){
      const prepare=/export function prepareGlass[\s\S]+?(?=export function warmGlass)/;
      const glass=readFileSync('src/glass.ts','utf8');
      const shared=glass.match(prepare)?.[0];
      if(!shared || !prepare.test(value.toString()))throw Error('Missing glass atlas preparation');
      // Older engines paint each visible control on its own canvas. Both
      // builds use the same view geometry for that fallback.
      const lens=/      lens\(\)\{[\s\S]+?(?=      drawn\(\))/;
      const view=glass.match(lens)?.[0];
      if(!view || !lens.test(value.toString()))throw Error('Missing toolbar lens');
      value=value.toString().replace(prepare,()=>shared)
        .replace(lens,()=>view.replace('paintPatch(back,box,w,h);','direct?.observe(back.canvas);paintPatch(back,box,w,h);'))
        .replaceAll('drawPaperLenses(atlas,camera)', 'drawPaperLenses(atlas,camera,movingPaper?source?.navigationGlassScale:1)');
    }
    if(path==='src/render/lens-texture.ts')value=value.toString()
      .replace('damage?:Box}', 'damage?:Box;paint:(x:number,y:number,w:number,h:number)=>void}')
      .replace('        gl.pixelStorei(gl.UNPACK_SKIP_PIXELS,dx);','        atlas.paint(dx,dy,dw,dh);\n        gl.pixelStorei(gl.UNPACK_SKIP_PIXELS,dx);');
    if(path==='src/render/live-lens.ts')value=value.toString()
      .replace('draw(atlas:LensAtlas,camera:Camera){','draw(atlas:LensAtlas,camera:Camera,quality:number){')
      .replace('Math.sqrt(4*1024*1024/(width*height)));','Math.sqrt(4*1024*1024/(width*height)))*quality;')
      .replace('drawPaperLenses(atlas:LensAtlas,camera:Camera){','drawPaperLenses(atlas:LensAtlas,camera:Camera,quality=1){')
      .replace('screen.draw(atlas,camera);','screen.draw(atlas,camera,quality);');
    if(path==='src/write.css')value=value.toString().replace('.paper-grid{position:absolute;pointer-events:none;', '.paper-grid{position:absolute;pointer-events:none;transform-origin:0 0;');
    if (path==='src/canvas.ts') value=tracePreviousRenderer(value.toString());
    if (path.startsWith('src/render/') && path.endsWith('.ts')) value=tracePreviousGPU(path,value.toString());
    mkdirSync(dirname(file),{recursive:true});
    writeFileSync(file,value);
  }
  execFileSync(process.execPath,[vite,'build'],{cwd:staging,stdio:'inherit',env:{...process.env,WRITE_PREVIOUS_BUILD:'1'}});
  execFileSync(process.execPath,[vite,'build'],{stdio:'inherit',env:{...process.env,WRITE_PREVIOUS_DIST:resolve(staging,'dist')}});
} finally {rmSync(staging,{recursive:true,force:true});}
