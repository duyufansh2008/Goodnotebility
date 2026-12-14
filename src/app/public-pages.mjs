import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { policies } from './policies.ts';
import { appName, homePath, workspacePath } from '../../shared/routes.ts';
import { privacy, privacyBoardPath, privacyDate, privacyLinks, privacyPath } from './privacy-copy.ts';

const origin = 'https://miles.bar';
const logoPath = '/write/goodnotebility-brand.png';
const termsPolicy = policies.find(policy => policy.path !== privacyPath);
const termsPath = termsPolicy.path;
const languages = {
  en: {
    name: 'English', language: 'Language',
    headline: 'Handwritten notes and document markup',
    intro: 'Goodnotebility is an open-source app for handwritten notes, drawing and PDF annotation. Use it on the web, iPhone or iPad.',
    open: 'Open the web app', demo: 'Try the practice board',
    google: 'How Goodnotebility uses Google',
    signIn: 'Google Sign-In identifies your account. If you allow Drive sync, Goodnotebility can back up and restore your boards using its private app folder in your Google Drive.',
    import: 'Importing Notability backups is a separate action. It asks for read-only Drive access to find and import your backups.',
    acceptableUse: 'Google APIs are used for sign-in, sync and import. Goodnotebility does not use Google APIs to generate or distribute non-consensual intimate imagery (NCII).',
  },
  'zh-Hans': {
    name: '简体中文', language: '语言',
    headline: '手写笔记与文档批注',
    intro: 'Goodnotebility 是一款开源笔记应用，可用于手写、绘图和 PDF 批注，支持网页、iPhone 和 iPad。',
    open: '打开网页版', demo: '试写画板',
    google: 'Goodnotebility 如何使用 Google',
    signIn: 'Google 登录用于识别账号。如果你授权 Drive 同步，Goodnotebility 会使用你自己的 Google Drive 应用专用目录备份和恢复画板。',
    import: '导入 Notability 备份时会另行请求 Drive 只读权限，用来查找和导入你的备份。',
    acceptableUse: 'Google API 用于登录、同步和导入。Goodnotebility 不使用 Google API 生成或传播未经当事人同意的私密图像（NCII）。',
  },
  'zh-Hant': {
    name: '繁體中文', language: '語言',
    headline: '手寫筆記與文件批註',
    intro: 'Goodnotebility 是一款開源筆記應用程式，可用來手寫、繪圖和批註 PDF，支援網頁、iPhone 和 iPad。',
    open: '開啟網頁版', demo: '試寫畫板',
    google: 'Goodnotebility 如何使用 Google',
    signIn: 'Google 登入用來識別帳戶。如果你授權 Drive 同步，Goodnotebility 會使用你自己的 Google Drive 應用程式專用資料夾備份及還原畫板。',
    import: '匯入 Notability 備份時會另外要求 Drive 唯讀權限，用來找出並匯入你的備份。',
    acceptableUse: 'Google API 用於登入、同步和匯入。Goodnotebility 不使用 Google API 產生或散布未經當事人同意的私密影像（NCII）。',
  },
};

const paths = {
  home: {url:homePath, file:'/write/about.html'},
  privacy: {url:privacyPath, file:privacyPath+'.html'},
  terms: {url:termsPath, file:'/write/Privacy/terms.html'},
};
const localizedUrl = (page, language) => language === 'en'
  ? paths[page].url
  : paths[page].file.replace('.html', '.'+language+'.html');

export const publicPages = Object.entries(paths).flatMap(([page, {file}]) =>
  Object.keys(languages).map(language => ({
    page, language, url: localizedUrl(page, language),
    file: language === 'en' ? file : localizedUrl(page, language),
  })));

export function publicPageAt(url) {
  // A cancelled or failed OAuth attempt must still reach the practice and sign-in screen.
  if (url.pathname === homePath && url.searchParams.get('google')) return undefined;
  return publicPages.find(page => page.url === url.pathname || page.file === url.pathname);
}

export function escapeHtml(text) {
  return text.replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;').replaceAll('"','&quot;');
}

export function renderPolicySections(sections) {
  return sections.map(([heading, body]) =>
    '<section><h2>'+escapeHtml(heading)+'</h2>'+
    body.split('\n\n').map(paragraph => '<p>'+escapeHtml(paragraph)+'</p>').join('')+'</section>').join('\n');
}

export function publicHtml({page, language, url}) {
  const style = readFileSync(new URL('../../public/about.css', import.meta.url));
  const stylePath = '/write/about.css?v='+createHash('sha256').update(style).digest('hex').slice(0, 12);
  const strings = languages[language];
  const policy = page === 'privacy' ? privacy[language] : termsPolicy.copy[language];
  const isHome = page === 'home';
  const title = isHome ? appName+' · '+strings.headline : policy.title+' · '+appName;
  const intro = isHome ? strings.intro : page === 'privacy' ? policy.intro : policy.sections[0][1];
  const alternates = Object.keys(languages).map(lang =>
    '<link rel="alternate" hreflang="'+lang+'" href="'+origin+localizedUrl(page,lang)+'">').join('\n');
  const languageLinks = Object.entries(languages).map(([lang,{name}]) =>
    '<a href="'+localizedUrl(page,lang)+'" lang="'+lang+'" hreflang="'+lang+'"'+
    (language===lang?' aria-current="page"':'')+'>'+name+'</a>').join('\n    ');
  const legalLinks = ['privacy','terms'].map(key => {
    const label = key === 'privacy' ? privacy[language].title : termsPolicy.copy[language].title;
    return '<a href="'+localizedUrl(key,language)+'"'+(page===key?' aria-current="page"':'')+'>'+label+'</a>';
  }).join('\n    ');
  const resources = privacyLinks.map((href, index) =>
    '<li><a href="'+href+'">'+escapeHtml(privacy[language].links[index])+'</a></li>').join('\n');
  const office = page === 'privacy'
    ? '<section><h2>'+escapeHtml(policy.resources)+'</h2><ul>'+resources+'</ul></section>'
    : '';
  const body = isHome ? `
  <header class="page-intro">
    <h1>${appName}</h1>
    <p class="headline">${escapeHtml(strings.headline)}</p>
    <p>${escapeHtml(intro)}</p>
    <div class="actions">
      <a class="button" href="${workspacePath}">${strings.open}</a>
      <a href="/write/index.html#try-write">${strings.demo}</a>
    </div>
  </header>
  <section>
    <h2>${strings.google}</h2>
    <p>${escapeHtml(strings.signIn)}</p>
    <p>${escapeHtml(strings.import)}</p>
    <p>${escapeHtml(strings.acceptableUse)}</p>
  </section>` : `
  <header class="page-intro">
    <h1>${escapeHtml(policy.title)}</h1>
    <p class="meta">${privacy[language].updated} <time datetime="${privacyDate}">${privacyDate}</time></p>
    ${page === 'privacy' ? '<p>'+escapeHtml(intro)+'</p>' : ''}
  </header>
  ${renderPolicySections(policy.sections)}
  ${office}
  <p><a href="${page === 'privacy' ? privacyBoardPath+'?lang='+language : termsPath+'.html?lang='+language}">${privacy[language].openBoard}</a></p>`;

  return `<!doctype html>
<html lang="${language}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>${escapeHtml(title)}</title>
<meta name="description" content="${escapeHtml(intro)}">
<meta name="theme-color" content="#faf9f5">
<link rel="canonical" href="${origin+url}">
${alternates}
<link rel="alternate" hreflang="x-default" href="${origin+paths[page].url}">
<link rel="icon" href="${logoPath}" type="image/png">
<link rel="stylesheet" href="${stylePath}">
</head>
<body class="${isHome ? 'home' : 'document'}">
<header class="masthead">
  <a class="brand" href="${localizedUrl('home',language)}">
    <img src="${logoPath}" width="34" height="34" alt="">
    <span lang="en">${appName}</span>
  </a>
  <nav aria-label="${privacy[language].resources}">${legalLinks}</nav>
</header>
<main>${body}
</main>
<footer>
  <nav aria-label="${strings.language}">${languageLinks}</nav>
</footer>
</body>
</html>
`;
}
