import { defineConfig } from 'vite';
import { svelte } from '@sveltejs/vite-plugin-svelte';
import { createHash } from 'node:crypto';
import { readdirSync, readFileSync, writeFileSync } from 'node:fs';

export default defineConfig({
  base: '/write/',
  plugins: [svelte(), {
    name: 'write-offline', apply: 'build',
    closeBundle() {
      const files=['index.html','changes.html','nib.svg','manifest.webmanifest',
        ...readdirSync('dist/assets').map(name=>'assets/'+name)];
      const hash=createHash('sha256');
      for(const name of files) hash.update(name).update(readFileSync('dist/'+name));
      const template=readFileSync('src/worker.js','utf8');
      writeFileSync('dist/sw.js',template.replace('__VERSION__',hash.digest('hex').slice(0,16)).replace('/*FILES*/[]',JSON.stringify(files)));
    }
  }]
});
