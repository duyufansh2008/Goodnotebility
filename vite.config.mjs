import { defineConfig } from 'vite';
import tailwindcss from '@tailwindcss/vite';
import { svelte } from '@sveltejs/vite-plugin-svelte';
import { createHash } from 'node:crypto';
import { cpSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname } from 'node:path';
import { policies, policyAt } from './src/policies.ts';
import { homeContent } from './src/home.ts';

function escapeHtml(text){
  return text.replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;').replaceAll('"','&quot;');
}

function writePolicyPages(shell){
  for(const policy of policies){
    const {title,sections}=policy.copy['zh-Hans'];
    const related=policies.find(link=>link!==policy);
    const article='<article style="max-width:42rem;max-height:100dvh;overflow:auto;margin:auto;padding:24px;line-height:1.65">'+
      '<nav><a href="/write/">Miles Write</a> · <a href="'+related.path+'">'+related.copy['zh-Hans'].title+'</a></nav>'+
      '<h1>'+escapeHtml(title)+'</h1>'+sections.map(([heading,body])=>'<h2>'+escapeHtml(heading)+'</h2><p>'+escapeHtml(body)+'</p>').join('')+'</article>';
    const path='dist/'+policy.path.slice('/write/'.length)+'.html';
    mkdirSync(dirname(path),{recursive:true});
    writeFileSync(path,shell.replace('<title>手写画布 · Miles</title>','<title>'+escapeHtml(title)+' · Miles Write</title>')
      .replace('content="为 Apple Pencil 设计的无限手写画布"','content="Miles Write · '+escapeHtml(title)+'"')
      .replace('</head>','<link rel="canonical" href="https://miles.bar'+policy.path+'"></head>')
      .replace('<div id="app"></div>','<div id="app">'+article+'</div>'));
  }
}

function writeHomeFallback(shell){
  const copy=homeContent['zh-Hans'];
  const links=policies.map(policy=>'<a href="'+policy.path+'">'+escapeHtml(policy.copy['zh-Hans'].title)+'</a>');
  const fallback='<noscript><main class="write-home"><div class="home-content">'+
    '<header class="home-masthead" lang="en">Miles Write</header>'+
    '<h1>'+escapeHtml(copy.headline.join(''))+'</h1><p>'+escapeHtml(copy.intro)+'</p>'+
    '<p>启用 JavaScript 后即可试写并使用 Google 登录。</p>'+
    '<p>'+links.join(' · ')+'</p></div></main></noscript>';
  const html=shell.replace('</body>',fallback+'</body>');
  writeFileSync('dist/index.html',html);
  return html;
}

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
    name: 'write-public-policies',
    configurePreviewServer(server){
      server.middlewares.use((req,_res,next)=>{
        const url=new URL(req.url,'http://localhost');
        const policy=policyAt(url.pathname);
        if(policy)req.url=policy.path+'.html'+url.search;
        next();
      });
    }
  }, {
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
      const baseHtml=readFileSync('dist/index.html','utf8');
      const homeHtml=writeHomeFallback(baseHtml);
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
      writePolicyPages(baseHtml);
      const workerMeta='<meta name="write-worker" content="./'+worker+'"></head>';
      const html=baseHtml.replace('</head>',workerMeta);
      const home=homeHtml.replace('</head>',workerMeta);
      writeFileSync('dist/index.html',home);
      // Older installed workers only recognize the original shell URL.
      writeFileSync('dist/open.html',home);
      writeFileSync('dist/admin.html',html);
      writeFileSync('dist/changes.html',html.replace('<title>手写画布','<title>画布更新记录'));
    }
  }]
});
