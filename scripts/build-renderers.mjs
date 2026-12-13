import {execFileSync} from 'node:child_process';
import {cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {dirname, resolve} from 'node:path';
import {baselineRevision} from '../src/render/preferences.mjs';
import {tracePreviousGPU,tracePreviousRenderer} from './trace-previous-renderer.mjs';

try{execFileSync('git',['cat-file','-e',baselineRevision+'^{commit}'],{stdio:'pipe'});}
catch{throw Error('Missing renderer baseline '+baselineRevision+'. Fetch full Git history before building.');}
const staging=mkdtempSync(resolve(tmpdir(),'write-renderers-'));
const git=(...args)=>execFileSync('git',args,{maxBuffer:8*1024*1024});
const vite=resolve('node_modules/vite/bin/vite.js');
try {
  const files=['index.html','word.html','package.json','tsconfig.json','vite.config.mjs','public','src','scripts'];
  for (const path of files) cpSync(path,resolve(staging,path),{recursive:true});
  symlinkSync(resolve('node_modules'),resolve(staging,'node_modules'),'dir');
  // The pinned sweep predates preloading on hover.
  const login=resolve(staging,'src/Login.tsx');
  writeFileSync(login,readFileSync(login,'utf8').replace('prepareTransitions,','').replaceAll('if(!powerSaving)void prepareTransitions();',''));
  const rendering=['src/canvas.ts','src/glass.ts','src/scene.ts','src/write.css',
    'src/render','src/components/liquid-glass','src/vendor/liquid-glass/controls/glass/runtime.ts'];
  const paths=git('ls-tree','-r','--name-only',baselineRevision,'--',...rendering).toString().trim().split('\n');
  for (const path of paths) {
    // The two renderers share the same ink and navigation surfaces.
    if(path==='src/render/navigation-paper.ts' || path==='src/render/paper.wgsl')continue;
    const file=resolve(staging,path==='src/glass.ts'?'src/glass-renderer.ts':path);
    let value=git('show',baselineRevision+':'+path);
    if(path==='src/scene.ts'){
      const query=readFileSync('src/scene.ts','utf8').match(/  inBox\(box:Box\)[\s\S]+?(?=    const old = this.entries.get\(stroke.id\);)/)?.[0];
      if(!query || !value.includes('    const old = this.entries.get(stroke.id);'))throw Error('Missing scene bounds query');
      value=value.toString().replace(/  get\(id:string\)[\s\S]+?(?=    const old = this.entries.get\(stroke.id\);)/,()=>query)
      .replace('import type { Box, Camera, InkItem, Item }','import type { Box, Camera, InkItem, Item, Stroke }')
      .replace('import { drawStroke','import { comparePaint, paintOrder, drawStroke')
      .replace('stroke.id.localeCompare(this.latestId)','paintOrder(stroke).localeCompare(this.latestId)')
      .replace('this.latestId=stroke.id','this.latestId=paintOrder(stroke)')
      .replace('a.stroke.id.localeCompare(b.stroke.id)','comparePaint(a.stroke,b.stroke)');
      if(!value.includes('comparePaint(') || !value.includes('paintOrder('))throw Error('Missing baseline paint order');
    }
    if(path==='src/glass.ts'){
      const prepare=/type PageFrame=[\s\S]+?(?=export function warmGlass)/;
      const glass=readFileSync('src/glass-renderer.ts','utf8');
      const shared=glass.match(prepare)?.[0];
      if(!shared || !prepare.test(value.toString()))throw Error('Missing glass atlas preparation');
      value=value.toString().replace(prepare,()=>shared);
    }
    if(path==='src/render/lens-texture.ts')value=value.toString()
      .replace('damage?:Box}', 'damage?:Box;paint:(x:number,y:number,w:number,h:number)=>void}')
      .replace('        gl.pixelStorei(gl.UNPACK_SKIP_PIXELS,dx);','        atlas.paint(dx,dy,dw,dh);\n        gl.pixelStorei(gl.UNPACK_SKIP_PIXELS,dx);');
    if(path==='src/write.css')value=value.toString().replace('.paper-grid{position:absolute;pointer-events:none;', '.paper-grid{position:absolute;pointer-events:none;transform-origin:0 0;');
    if (path==='src/canvas.ts') {
      // Both renderers share gesture ownership and cancellation, not their drawing paths.
      const current=readFileSync(path,'utf8');
      const gestures=current.match(/  onFilePinch\?[\s\S]+?(?=  zoom\(z:number)/)?.[0];
      if(!gestures)throw Error('Missing shared canvas gestures');
      value=tracePreviousRenderer(value.toString())
        .replace(/  private pair\(\) \{[\s\S]*?(?=  zoom\(z:number)/,gestures)
        .replace('this.finger=finger;this.gesture=undefined;', 'this.finishPinch(false);this.finger=finger;this.gesture=undefined;')
        .replace('this.touches=contacts;', "if(event.type==='touchcancel')this.finishPinch(false);this.touches=contacts;")
        .replace('if (!this.nativeHands && this.touches.delete(e.pointerId))', 'if(!this.nativeHands && this.touches.has(e.pointerId))this.finishPinch(false);if (!this.nativeHands && this.touches.delete(e.pointerId))')
        .replace('private interrupt() {', 'private interrupt() { this.finishPinch(false);');
    }
    if (path.startsWith('src/render/') && path.endsWith('.ts')) value=tracePreviousGPU(path,value.toString());
    mkdirSync(dirname(file),{recursive:true});
    writeFileSync(file,value);
  }
  execFileSync(process.execPath,[vite,'build'],{cwd:staging,stdio:'inherit',env:{...process.env,WRITE_PREVIOUS_BUILD:'1'}});
  execFileSync(process.execPath,[vite,'build'],{stdio:'inherit',env:{...process.env,WRITE_PREVIOUS_DIST:resolve(staging,'dist')}});
} finally {rmSync(staging,{recursive:true,force:true});}
