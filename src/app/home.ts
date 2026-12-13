import type { Item, Point, Stroke } from '../ink/ink';
import { language, tr } from '../locales/i18n.ts';
import type { Language } from '../../shared/language';

export const homeContent = {
  'zh-Hans': {
    headline: '让想法跃然纸上。',
    productTitle: '手写笔记与文档批注',
    intro: 'Goodnotebility 是一款开源手写笔记应用。用 Apple Pencil、手指或鼠标写笔记、绘制示意图，或在 PDF、Word 和 PowerPoint 上批注。',
    try: '试写一笔',
    demo: '试写画板',
    paperTitle: '一笔，新的想法',
    paperNote: '沿着曲线写下你的批注',
    featureTitle: '从第一笔到下一步',
    cards: [
      ['手写与绘图', '铅笔与荧光笔随手切换。长按笔尾整理形状，双指缩放查看细节。'],
      ['在资料上批注', '打开 PDF、照片、Word 与 PowerPoint，直接在页面上圈画和记笔记。'],
      ['边写边问', '把画板上的公式或图交给助教，再把解答带回画板。'],
    ],
    openWorkspace: '打开个人画板',
    useTitle: 'Google 登录和 Drive 同步',
    googleUse: '公开介绍和试写无需登录。Google 登录使用账号标识打开个人画板，并用已验证的电子邮件判断能否编辑共享更新日志。登录时会同时请求 Google Drive 权限。授权后默认同步到你自己的应用专用目录，可在设置里关闭。',
    tutorTitle: '画布助教的用途',
    tutorUse: '助教提供学习讲解、文字、表格和结构化教学图。它不生成、修改或分发照片、肖像或未经当事人同意的私密图像。Google API 仅用于登录和可选同步，不用于这些活动。',
    enableDemo: '启用 JavaScript 后即可试写画板。',
  },
  'zh-Hant': {
    headline: '讓想法躍然紙上。',
    productTitle: '手寫筆記與文件批註',
    intro: 'Goodnotebility 是一款開源手寫筆記應用程式。用 Apple Pencil、手指或滑鼠寫筆記、畫示意圖，或在 PDF、Word 和 PowerPoint 上批註。',
    try: '試寫一筆',
    demo: '試寫畫板',
    paperTitle: '一筆，新的想法',
    paperNote: '沿著曲線寫下你的批註',
    featureTitle: '從第一筆到下一步',
    cards: [
      ['手寫與繪圖', '隨手切換鉛筆與螢光筆。長按筆尾整理形狀，雙指縮放查看細節。'],
      ['在資料上批註', '開啟 PDF、照片、Word 與 PowerPoint，直接在頁面上圈畫和寫筆記。'],
      ['邊寫邊問', '把畫板上的公式或圖交給助教，再把解答帶回畫板。'],
    ],
    openWorkspace: '開啟個人畫板',
    useTitle: 'Google 登入及 Drive 同步',
    googleUse: '公開介紹和試寫無需登入。Google 登入使用帳戶識別碼開啟個人畫板，並用已驗證的電子郵件判斷能否編輯共用更新日誌。登入時會同時要求 Google Drive 權限。授權後預設同步至你自己的應用程式專用資料夾，可在設定中關閉。',
    tutorTitle: '畫布助教的用途',
    tutorUse: '助教提供學習講解、文字、試算表和結構化教學圖。它不產生、修改或散布照片、人像或未經當事人同意的私密影像。Google API 僅用於登入和選用同步，不用於這些活動。',
    enableDemo: '啟用 JavaScript 後即可試寫畫板。',
  },
  en: {
    headline: 'Let ideas take shape.',
    productTitle: 'Handwriting and document annotation',
    intro: 'Goodnotebility is an open-source app for handwritten notes and document annotation. Use Apple Pencil, a finger or a mouse to take notes, draw diagrams and mark up PDF, Word and PowerPoint files.',
    try: 'Try a stroke',
    demo: 'Practice board',
    paperTitle: 'An idea takes shape',
    paperNote: 'Try adding a note to the curve',
    featureTitle: 'From the first stroke',
    cards: [
      ['Write and draw', 'Switch between pencil and highlighter. Hold to tidy a shape and pinch to zoom in.'],
      ['Mark up documents', 'Open a PDF, photo, Word or PowerPoint file and write directly on the page.'],
      ['Ask as you write', 'Show the tutor a diagram or equation on your canvas, then bring its answer back onto the board.'],
    ],
    openWorkspace: 'Open personal boards',
    useTitle: 'Google sign-in and Drive sync',
    googleUse: 'You can read about the app and try the board without signing in. Google sign-in uses your account identifier to open personal boards and your verified email to check whether you may edit shared release notes. Sign-in also asks for Google Drive access. If you grant it, boards sync by default to the app’s private folder in your own Google Drive. You can turn sync off in Settings.',
    tutorTitle: 'What the canvas tutor does',
    tutorUse: 'The tutor explains learning material and creates text, spreadsheets and structured educational diagrams. It does not create, edit or distribute photos, portraits or non-consensual intimate imagery (NCII). Google APIs are used only for sign-in and optional sync, never for these activities.',
    enableDemo: 'Enable JavaScript to try the practice board.',
  },
} satisfies Record<Language, unknown>;

export const homeCopy = homeContent[language];
export const loginLabel = tr('使用 Google 账户登录');

// The demonstration uses the board's actual editable items and drawing renderer.
export function homeSample(width: number, height: number): Item[] {
  const left = width < 460 ? 22 : 42;
  const inner = Math.max(110, Math.min(480, width-left-82));
  const top = Math.min(154, height * .36);
  const bottom = Math.max(top+50, height-78);
  const plot = (x: number, y: number) => [left+inner*x, top+(bottom-top)*y];
  const line = (id: number, positions: number[][], color: string, size: number, tool: Stroke['tool']='pencil'): Stroke => {
    const points: Point[] = positions.map(([x,y],t)=>({x,y,t,p:.55,alt:Math.PI/2,az:0,roll:0}));
    return {id:'000000000000000-demo-'+id, tool, size, angle:.4, points, color};
  };
  const curve = Array.from({length: 85},(_,i)=>{
    const s=i/84;
    return plot(.045+.91*s,.80-.68*s+.23*Math.sin(s*2.6*Math.PI)*Math.sin(s*Math.PI));
  });
  const highlight = Array.from({length: 36},(_,i)=>plot(.47+.39*i/35,.38-.17*i/35));
  return [
    {id:'000000000000000-demo-0', tool:'text', x:left, y:30, width:inner+28, size:width<460?22:30, color:'#122844', text:homeCopy.paperTitle},
    {id:'000000000000000-demo-1', tool:'text', x:left, y:width<460?73:88, width:inner+30, size:14, color:'#325473', text:homeCopy.paperNote},
    line(2,[plot(0,.02),plot(0,1),plot(1,1)],'#9aaab9',2),
    line(3,highlight,'#70dfb8',22,'marker'),
    line(4,curve,'#1855b4',5),
    line(5,[plot(.74,.51),plot(.79,.40),plot(.84,.51)],'#225b9d',3),
    line(6,[plot(.79,.40),plot(.79,.71)],'#225b9d',3),
  ];
}
