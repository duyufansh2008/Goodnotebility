import {renderLoader} from './scripts/render-loader.mjs';
import { defineConfig } from 'vite';
import tailwindcss from '@tailwindcss/vite';
import { svelte } from '@sveltejs/vite-plugin-svelte';
import { createHash } from 'node:crypto';
import { cpSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { brotliCompressSync, constants as zlib } from 'node:zlib';
import { policies, policyAt } from './src/app/policies.ts';
import { privacyBoardPath, privacyPath } from './src/app/privacy-copy.ts';
import { escapeHtml, privacyHtml, privacyPages } from './src/app/privacy-pages.mjs';
import { homeContent } from './src/app/home.ts';
import { appName, homePath, journalPath, settingsPath, workspacePath } from './shared/routes.ts';

function writePolicyPages(shell,appearancePath){
  for(const [language,path] of Object.entries(privacyPages)){
    const file=path===privacyPath?path+'.html':path;
    writeFileSync('dist/'+file.slice('/write/'.length),privacyHtml(language).replace('/write/appearance.js',appearancePath));
  }
  cpSync('src/app/privacy-reader.css','dist/privacy-reader.css');
  for(const policy of policies){
    const {title,sections}=policy.copy['zh-Hans'];
    const related=policies.find(link=>link!==policy);
    const article='<article style="max-width:42rem;max-height:100dvh;overflow:auto;margin:auto;padding:24px;line-height:1.65">'+
      '<nav><a href="/write/">' + appName + '</a> · <a href="'+related.path+'">'+related.copy['zh-Hans'].title+'</a></nav>'+
      '<h1>'+escapeHtml(title)+'</h1>'+sections.map(([heading,body])=>'<h2>'+escapeHtml(heading)+'</h2>'+
        body.split('\n\n').map(paragraph=>'<p>'+escapeHtml(paragraph)+'</p>').join('')).join('')+'</article>';
    const route=policy.path===privacyPath?privacyBoardPath:policy.path+'.html';
    const path='dist/'+route.slice('/write/'.length);
    mkdirSync(dirname(path),{recursive:true});
    writeFileSync(path,shell.replace('<title>手写画布 · '+appName+'</title>','<title>'+escapeHtml(title)+' · '+appName+'</title>')
      .replace('content="为 Apple Pencil 设计的无限手写画布"','content="'+appName+' · '+escapeHtml(title)+'"')
      .replace('</head>','<link rel="canonical" href="https://miles.bar'+policy.path+'"></head>')
      .replace('<div id="app"></div>','<div id="app">'+article+'</div>'));
  }
}

function homeHtml(shell){
  const copy=homeContent.en;
  const links=policies.map(policy=>'<a href="'+policy.path+'">'+escapeHtml(policy.copy.en.title)+'</a>').join('');
  const features=copy.cards.map(([title,description])=>'<article><h3>'+escapeHtml(title)+'</h3><p>'+escapeHtml(description)+'</p></article>').join('');
  const html=`<main class="write-home">
    <header class="home-masthead"><a class="home-brand" href="${homePath}">${appName}</a></header>
    <div class="home-content">
      <section class="home-hero"><div class="home-intro">
        <h1>${appName}</h1><p class="home-tagline">${copy.headline}</p><p class="home-lede">${copy.intro}</p>
        <section class="home-login"><a href="${workspacePath}">${copy.openWorkspace}</a><nav class="policy-links">${links}</nav><p>${copy.enableDemo}</p></section>
      </div></section>
      <section class="home-features" id="features"><h2>${copy.featureTitle}</h2><div class="home-feature-list">${features}</div></section>
      <section class="home-usage" id="google-data"><h2>${copy.useTitle}</h2><p>${copy.googleUse}</p><h2 id="ai-use">${copy.tutorTitle}</h2><p>${copy.tutorUse}</p></section>
    </div></main>`;
  return shell.replace('lang="zh-Hans"','lang="en"')
    .replace('<title>手写画布 · '+appName+'</title>','<title>'+appName+' · '+escapeHtml(copy.productTitle)+'</title>')
    .replace('content="为 Apple Pencil 设计的无限手写画布"','content="'+escapeHtml(copy.intro)+'"')
    .replace('</head>','<link rel="canonical" href="https://miles.bar'+homePath+'"></head>')
    .replace('<div id="app"></div>','<div id="app">'+html+'</div>');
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
    configureServer(server){
      server.middlewares.use((req,res,next)=>{
        const url=new URL(req.url,'http://localhost');
        const reader=Object.entries(privacyPages).find(([,path])=>url.pathname===path);
        if(reader){
          res.setHeader('Content-Type','text/html; charset=utf-8');
          res.end(privacyHtml(reader[0]));
        }else if(url.pathname==='/write/privacy-reader.css'){
          res.setHeader('Content-Type','text/css; charset=utf-8');
          res.end(readFileSync('src/app/privacy-reader.css'));
        }else if([privacyBoardPath,workspacePath,settingsPath,journalPath,'/write/admin.html'].includes(url.pathname)){
          req.url='/write/index.html'+url.search;
          next();
        }else next();
      });
    },
    configurePreviewServer(server){
      server.middlewares.use((req,_res,next)=>{
        const url=new URL(req.url,'http://localhost');
        if(!url.pathname.endsWith('.html')){
          const policy=policyAt(url.pathname);
          if(policy)req.url=policy.path+'.html'+url.search;
        }
        next();
      });
    }
  }, {
    name: 'write-offline', apply: 'build',
    closeBundle() {
      if(process.env.WRITE_PREVIOUS_BUILD==='1')return;
      const pdfDir='assets/pdfjs-'+JSON.parse(readFileSync('node_modules/pdfjs-dist/package.json','utf8')).version;
      cpSync('node_modules/@web-ppt/core/LICENSE','dist/assets/LICENSE-web-ppt.txt');
      cpSync('node_modules/@sherpaw/asr/LICENSE','dist/assets/LICENSE-sherpaw.txt');
      cpSync('node_modules/fflate/LICENSE','dist/assets/LICENSE-fflate.txt');
      cpSync('node_modules/katex-canvas/LICENSE','dist/assets/LICENSE-katex-canvas.txt');
      cpSync('node_modules/pdfjs-dist/wasm','dist/'+pdfDir+'/wasm',{recursive:true});
      for(const dir of ['cmaps','standard_fonts'])for(const name of readdirSync('node_modules/pdfjs-dist/'+dir)){
        if(name.startsWith('LICENSE'))cpSync('node_modules/pdfjs-dist/'+dir+'/'+name,'dist/'+pdfDir+'/'+dir+'/'+name);
      }
      const appearance=readFileSync('dist/appearance.js');
      const appearanceAsset='assets/appearance-'+createHash('sha256').update(appearance).digest('hex').slice(0,16)+'.js';
      const appearancePath='/write/'+appearanceAsset;
      writeFileSync('dist/'+appearanceAsset,appearance);
      let baseHtml=readFileSync('dist/index.html','utf8').replace('/write/appearance.js',appearancePath);
      if(process.env.WRITE_PREVIOUS_DIST)baseHtml=renderLoader(baseHtml,process.env.WRITE_PREVIOUS_DIST);
      const landing=homeHtml(baseHtml);
      writeFileSync('dist/index.html',landing);
      writeFileSync('dist/open.html',baseHtml);
      writeFileSync('dist/admin.html',baseHtml);
      const journalHtml=baseHtml.replace('<title>手写画布','<title>画布更新记录');
      writeFileSync('dist/changes.html',journalHtml);
      const settingsHtml=baseHtml.replace('<title>手写画布','<title>设置');
      writeFileSync('dist/settings.html',settingsHtml);
      const files=['index.html','open.html','admin.html','settings.html','changes.html','word.html','nib.svg','goodnotebility-192.png','goodnotebility-512.png','manifest.webmanifest','manifest.en.webmanifest','manifest.zh-Hant.webmanifest','offline-key.json',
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
      writePolicyPages(baseHtml,appearancePath);
      const workerMeta='<meta name="write-worker" content="./'+worker+'"></head>';
      const html=baseHtml.replace('</head>',workerMeta);
      writeFileSync('dist/index.html',landing.replace('</head>',workerMeta));
      writeFileSync('dist/open.html',html);
      writeFileSync('dist/admin.html',html);
      writeFileSync('dist/changes.html',journalHtml.replace('</head>',workerMeta));
      writeFileSync('dist/settings.html',settingsHtml.replace('</head>',workerMeta));
      // Compress the finished files, after the offline worker and HTML are generated.
      for(const file of readdirSync('dist',{recursive:true,withFileTypes:true})){
        if(!file.isFile() || !/\.(?:html|css|js|mjs|json|svg|webmanifest|txt)$/.test(file.name))continue;
        const path=join(file.parentPath,file.name), data=readFileSync(path);
        if(data.length<256)continue;
        const compressed=brotliCompressSync(data,{params:{
          [zlib.BROTLI_PARAM_MODE]:zlib.BROTLI_MODE_TEXT,
          [zlib.BROTLI_PARAM_QUALITY]:9
        }});
        if(compressed.length<data.length)writeFileSync(path+'.br',compressed);
      }
    }
  }]
});
