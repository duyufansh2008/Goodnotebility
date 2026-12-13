// Reuse the project's 24-point vectors as template images in the native asset catalog.
import { readFileSync, mkdirSync, writeFileSync } from 'node:fs';
const src = readFileSync(new URL('../../src/components/Icon.svelte', import.meta.url), 'utf8');
const paths = [...src.matchAll(/(\w+):'([mM][^']+)'/g)];
if (paths.length < 20) throw Error('Check Icon.svelte format');
const mark = readFileSync(new URL('../../src/assistant/AssistantMark.svelte', import.meta.url), 'utf8').match(/<path id=\{id\+'-mark'\} d="([^"]+)"/);
if (!mark) throw Error('Check AssistantMark.svelte format');
paths.push(['', 'assistant-mark', mark[1]]);
for (const [, key, path] of paths) {
  const out = new URL(`../MilesWrite/Assets.xcassets/desk-${key}.imageset/`, import.meta.url);
  const save = (name, value) => {
    const url = new URL(name, out);
    if (!process.argv.includes('--check')) writeFileSync(url, value);
    else if (readFileSync(url, 'utf8') !== value) throw Error('Update ' + name);
  };
  if (!process.argv.includes('--check')) mkdirSync(out, { recursive: true });
  save(key+'.svg', key === 'assistant-mark'
    ? `<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24"><path fill="#000000" d="${path}"/></svg>\n`
    : `<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="#000000" stroke-width="${key==='more'?3.2:1.7}" stroke-linecap="round" stroke-linejoin="round"><path d="${path}"/></svg>\n`);
  save('Contents.json', JSON.stringify({
    images: [{ filename:key+'.svg', idiom:'universal' }],
    info: { author:'xcode', version:1 },
    properties: { 'preserves-vector-representation':true, 'template-rendering-intent':'template' }
  },null,2)+'\n');
}
console.log(paths.length+' icons from Icon.svelte');
const brand = readFileSync(new URL('../../public/nib.svg', import.meta.url), 'utf8');
const brandAsset = new URL('../MilesWrite/Assets.xcassets/Brand.imageset/Brand.svg', import.meta.url);
if (!process.argv.includes('--check')) writeFileSync(brandAsset, brand);
else if (readFileSync(brandAsset, 'utf8') !== brand) throw Error('Run node ios/ci/icons.mjs to refresh Brand.svg');
