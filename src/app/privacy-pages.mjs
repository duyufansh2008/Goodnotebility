import { policies } from './policies.ts';
import { appName } from '../../shared/routes.ts';
import { privacy, privacyBoardPath, privacyDate, privacyLinks, privacyPath } from './privacy-copy.ts';

const languages = {en:'English','zh-Hans':'简体中文','zh-Hant':'繁體中文'};

export const privacyPages = {
  en: privacyPath,
  'zh-Hans': privacyPath+'.zh-Hans.html',
  'zh-Hant': privacyPath+'.zh-Hant.html',
};

export function escapeHtml(text){
  return text.replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;').replaceAll('"','&quot;');
}

export function privacyHtml(language){
  const copy=privacy[language];
  const terms=policies.find(policy=>policy.path!==privacyPath);
  const title=copy.title+' · '+appName;
  const alternates=Object.entries(privacyPages).map(([lang,path])=>
    '<link rel="alternate" hreflang="'+lang+'" href="https://miles.bar'+path+'">').join('');
  const switcher=Object.entries(privacyPages).map(([lang,path])=>
    '<a href="'+path+'" lang="'+lang+'" hreflang="'+lang+'"'+(language===lang?' aria-current="page"':'')+'>'+languages[lang]+'</a>').join('');
  const sections=copy.sections.map(([heading,body],i)=>
    '<section id="section-'+(i+1)+'"><h2>'+escapeHtml(heading)+'</h2>'+
    body.split('\n\n').map(paragraph=>'<p>'+escapeHtml(paragraph)+'</p>').join('')+'</section>').join('');
  const toc=copy.sections.map(([heading],i)=>
    '<li><a href="#section-'+(i+1)+'">'+escapeHtml(heading)+'</a></li>').join('');
  const links=privacyLinks.map((url,i)=>'<li><a href="'+url+'" rel="noreferrer">'+escapeHtml(copy.links[i])+'</a></li>').join('');
  return `<!doctype html>
<html lang="${language}"><head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>${escapeHtml(title)}</title><meta name="description" content="${escapeHtml(copy.intro)}">
<link rel="canonical" href="https://miles.bar${privacyPages[language]}">
${alternates}<link rel="alternate" hreflang="x-default" href="https://miles.bar${privacyPath}">
<link rel="icon" href="/write/nib.svg" type="image/svg+xml"><link rel="apple-touch-icon" href="/write/goodnotebility-192.png">
<meta name="theme-color" content="#f6f7f9"><script src="/write/appearance.js"></script>
<link rel="stylesheet" href="/write/privacy-reader.css">
</head><body>
<header class="privacy-header">
  <a class="privacy-brand" href="/write/" lang="en">${appName}</a>
  <nav class="privacy-languages" aria-label="Languages">${switcher}</nav>
</header>
<main class="privacy-reading">
  <header class="privacy-intro">
    <h1>${escapeHtml(copy.title)}</h1>
    <div class="privacy-meta"><span>${escapeHtml(copy.operator)}</span><span>${escapeHtml(copy.updated)} <time datetime="${privacyDate}">${privacyDate}</time></span></div>
    <p>${escapeHtml(copy.intro)}</p>
    <div class="privacy-actions">
      <a class="privacy-edit" href="${privacyBoardPath}?lang=${language}">${escapeHtml(copy.openBoard)}</a>
      <a href="${terms.path}">${escapeHtml(terms.copy[language].title)}</a>
    </div>
  </header>
  <div class="privacy-layout">
    <article class="privacy-document">
      ${sections}
      <section id="data-controls"><h2>${escapeHtml(copy.resources)}</h2><ul>${links}</ul></section>
    </article>
    <nav class="privacy-contents" aria-labelledby="privacy-contents-title">
      <h2 id="privacy-contents-title">${escapeHtml(copy.contents)}</h2>
      <ul>${toc}<li><a href="#data-controls">${escapeHtml(copy.resources)}</a></li></ul>
    </nav>
  </div>
</main></body></html>`;
}
