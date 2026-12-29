// Each entry owns its fixtures and closes its own browser or loopback server.
import { readdirSync } from 'node:fs';
import { spawnSync } from 'node:child_process';

const group = process.argv[2];
const dirs = readdirSync('tests', {withFileTypes:true})
  .filter(entry => entry.isDirectory() && entry.name !== 'fixtures')
  .map(entry => entry.name).sort();
if (group !== 'all' && !dirs.includes(group)) {
  throw Error('Choose a test group: ' + [...dirs, 'all'].join(', '));
}
const files = (group === 'all' ? dirs : [group]).flatMap(dir =>
  readdirSync('tests/' + dir).filter(name => /\.(mjs|ts)$/.test(name)).sort()
    .map(name => 'tests/' + dir + '/' + name));
if (!files.length) throw Error('Empty test group ' + group);
if (process.env.WRITE_CI_INCLUDE_HOME==='1' && (group!=='smoke' || !files.includes('tests/smoke/browser.mjs'))) {
  throw Error('Missing browser entry for combined home coverage');
}
if (process.argv.includes('--list')) {
  console.log(files.join('\n'));
  process.exit(0);
}
if (process.env.WRITE_URL || process.env.WRITE_PUBLIC_URL) {
  throw Error('Grouped tests use isolated local data. Unset WRITE_URL and WRITE_PUBLIC_URL.');
}
const failed = [];
for (const file of files) {
  console.log('\n▶ ' + file);
  const run = spawnSync(file.endsWith('.ts') ? 'bun' : process.execPath, [file], {stdio:'inherit'});
  if (run.error) throw run.error;
  if (run.signal) throw Error(file + ' interrupted by ' + run.signal);
  if (run.status !== 0) failed.push(file);
}
console.log('\n' + (files.length - failed.length) + '/' + files.length + ' passed');
if (failed.length) {
  console.error('Failed:\n' + failed.join('\n'));
  process.exitCode = 1;
}
