import {execFileSync} from 'node:child_process';
import {cpSync, mkdtempSync, rmSync, symlinkSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join, resolve} from 'node:path';

// The previous renderer is a source overlay. All other modules come from this checkout.
const check = process.argv[2] === '--check';
const staging = mkdtempSync(join(tmpdir(), 'write-renderers-'));
const vite = resolve('node_modules/vite/bin/vite.js');
try {
  for (const path of ['index.html','word.html','package.json','tsconfig.json','vite.config.mjs','src','shared','scripts']) {
    cpSync(path, join(staging,path), {recursive:true});
  }
  cpSync('compat/previous', join(staging,'src'), {recursive:true});
  symlinkSync(resolve('node_modules'), join(staging,'node_modules'), 'junction');
  if (check) {
    const checker = resolve('node_modules/svelte-check/bin/svelte-check');
    execFileSync(process.execPath, [checker,'--tsconfig','./tsconfig.json'], {cwd:staging,stdio:'inherit'});
  } else {
    cpSync('public', join(staging,'public'), {recursive:true});
    execFileSync(process.execPath, [vite,'build'], {cwd:staging,stdio:'inherit',env:{...process.env,WRITE_PREVIOUS_BUILD:'1'}});
    execFileSync(process.execPath, [vite,'build'], {stdio:'inherit',env:{...process.env,WRITE_PREVIOUS_DIST:join(staging,'dist')}});
  }
} finally {
  rmSync(staging, {recursive:true,force:true});
}
