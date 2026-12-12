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
    const file=resolve(staging,path);
    let value=git('show',baselineRevision+':'+path);
    if (path==='src/canvas.ts') value=tracePreviousRenderer(value.toString());
    if (path.startsWith('src/render/') && path.endsWith('.ts')) value=tracePreviousGPU(path,value.toString());
    mkdirSync(dirname(file),{recursive:true});
    writeFileSync(file,value);
  }
  execFileSync(process.execPath,[vite,'build'],{cwd:staging,stdio:'inherit',env:{...process.env,WRITE_PREVIOUS_BUILD:'1'}});
  execFileSync(process.execPath,[vite,'build'],{stdio:'inherit',env:{...process.env,WRITE_PREVIOUS_DIST:resolve(staging,'dist')}});
} finally {rmSync(staging,{recursive:true,force:true});}
