import { defineConfig } from 'vite';
import { svelte } from '@sveltejs/vite-plugin-svelte';
import { createHash } from 'node:crypto';
import { readdirSync, readFileSync, writeFileSync } from 'node:fs';

export default defineConfig({
  base: '/write/',
  plugins: [svelte(), {
    name: 'write-offline', apply: 'build',
    closeBundle() {
      const files=['index.html','nib.svg','manifest.webmanifest',
        ...readdirSync('dist/assets').map(name=>'assets/'+name)];
      const hash=createHash('sha256');
      for(const name of files) hash.update(name).update(readFileSync('dist/'+name));
      const template=readFileSync('src/worker.js','utf8');
      const version=hash.update(template).digest('hex').slice(0,16);
      const html=readFileSync('dist/index.html','utf8').replace('</head>',
        '<meta name="write-worker" content="./sw.js?rev='+version+'"></head>');
      writeFileSync('dist/index.html',html);
      // Older installed workers only recognize the original shell URL.
      writeFileSync('dist/open.html',html);
      writeFileSync('dist/changes.html',html.replace('<title>手写画布','<title>画布更新记录'));
      writeFileSync('dist/sw.js',template.replace('__VERSION__',version).replace('/*FILES*/[]',JSON.stringify(files)));
    }
  }]
});
