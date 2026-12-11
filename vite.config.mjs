import { defineConfig } from 'vite';
import tailwindcss from '@tailwindcss/vite';
import { svelte } from '@sveltejs/vite-plugin-svelte';
import { createHash } from 'node:crypto';
import { cpSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';

export default defineConfig({
  base: '/write/',
  worker:{format:'es'},
  build:{
    // Production's font policy permits same-origin files. Keep even the smallest KaTeX face on that origin.
    assetsInlineLimit:file=>/\/KaTeX_[^/]+\.woff2$/.test(file)?false:undefined,
    rolldownOptions:{input:{index:'index.html',word:'word.html'},output:{
      // The Thesys chart library exposes Lucide's icon catalog as dynamic modules.
      // Group the catalog so offline installation needs one request for the icons.
      codeSplitting:{groups:[{name:'intelligent-icons',test:/[/\\]lucide-react[/\\]dist[/\\]esm[/\\]icons[/\\]/}]},
      assetFileNames:asset=>asset.names.some(n=>n.endsWith('.mjs'))?'assets/[name]-[hash].js':'assets/[name]-[hash][extname]'}}
  },
  plugins: [svelte(), tailwindcss(), {
    name: 'write-offline', apply: 'build',
    closeBundle() {
      const pdfDir='assets/pdfjs-'+JSON.parse(readFileSync('node_modules/pdfjs-dist/package.json','utf8')).version;
      cpSync('node_modules/@web-ppt/core/LICENSE','dist/assets/LICENSE-web-ppt.txt');
      cpSync('node_modules/fflate/LICENSE','dist/assets/LICENSE-fflate.txt');
      cpSync('node_modules/katex-canvas/LICENSE','dist/assets/LICENSE-katex-canvas.txt');
      cpSync('node_modules/pdfjs-dist/wasm','dist/'+pdfDir+'/wasm',{recursive:true});
      for(const dir of ['cmaps','standard_fonts'])for(const name of readdirSync('node_modules/pdfjs-dist/'+dir)){
        if(name.startsWith('LICENSE'))cpSync('node_modules/pdfjs-dist/'+dir+'/'+name,'dist/'+pdfDir+'/'+dir+'/'+name);
      }
      const files=['index.html','word.html','nib.svg','manifest.webmanifest','manifest.en.webmanifest','manifest.zh-Hant.webmanifest','offline-key.json',
        ...readdirSync('dist/assets',{recursive:true,withFileTypes:true}).filter(e=>e.isFile()).map(e=>e.parentPath.slice(5)+'/'+e.name).sort()];
      const hash=createHash('sha256');
      for(const name of files) hash.update(name).update(readFileSync('dist/'+name));
      const template=readFileSync('src/worker.js','utf8');
      const version=hash.update(template).digest('hex').slice(0,16);
      const worker='sw-'+version+'.js';
      const script=template.replace('__VERSION__',version).replace('/*FILES*/[]',JSON.stringify(files));
      writeFileSync('dist/'+worker,script);
      // Existing registrations still check the original path.
      writeFileSync('dist/sw.js',script);
      const html=readFileSync('dist/index.html','utf8').replace('</head>',
        '<meta name="write-worker" content="./'+worker+'"></head>');
      writeFileSync('dist/index.html',html);
      // Older installed workers only recognize the original shell URL.
      writeFileSync('dist/open.html',html);
      writeFileSync('dist/admin.html',html);
      writeFileSync('dist/changes.html',html.replace('<title>手写画布','<title>画布更新记录'));
    }
  }]
});
