import {createHash} from 'node:crypto';
import {cpSync,readFileSync,writeFileSync} from 'node:fs';
import {join} from 'node:path';

export function renderLoader(html, previousDist) {
  cpSync(join(previousDist,'assets'),'dist/assets',{recursive:true,force:false});
  const previous=readFileSync(join(previousDist,'index.html'),'utf8');
  const entries=source=>{
    const module=source.match(/<script type="module"[^>]+src="([^"]+)"/)?.[1];
    if (!module) throw Error('Missing built renderer entry');
    return {module,styles:[...source.matchAll(/<link rel="stylesheet"[^>]+href="([^"]+)"/g)].map(match=>match[1])};
  };
  const prefs=readFileSync('src/render/preferences.mjs','utf8');
  const profiles={current:entries(html),previous:entries(previous)};
  const script=prefs+`
const variant=renderVariant();
const selected=${JSON.stringify(profiles)}[variant];
document.documentElement.dataset.renderVariant=variant;
document.documentElement.dataset.renderBuild=selected.module.split('/').pop().split('.').shift();
for (const href of selected.styles) {
  const link=document.createElement('link');
  link.rel='stylesheet';link.href=href;
  document.head.append(link);
}
void import(selected.module);
`;
  const name='assets/render-entry-'+createHash('sha256').update(script).digest('hex').slice(0,16)+'.js';
  writeFileSync('dist/'+name,script);
  return html.replace(/<script type="module"[^>]+><\/script>/,'<script type="module" src="/write/'+name+'"></script>')
    .replace(/<link rel="(?:stylesheet|modulepreload)"[^>]+>/g,'');
}
