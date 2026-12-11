import type { Item, Point, Stroke } from './ink';
import { language, tr } from './i18n.ts';
import type { Language } from './language';

export const homeContent = {
  'zh-Hans': {
    headline: ['让想法', '跃然纸上。'],
    intro: '为 Apple Pencil 设计的无限手写画板。写笔记、批注文档，或把正在思考的问题交给画布助教。',
    features: '产品介绍',
    signIn: '登录',
    try: '试写一笔',
    demo: '试写画板',
    hint: '用笔、手指或鼠标写一笔。离开后清空试写内容。',
    paperTitle: '一笔，新的想法',
    paperNote: '沿着曲线写下你的批注',
    featureTitle: '从第一笔到下一步',
    cards: [
      ['手写与绘图', '铅笔与荧光笔随手切换。长按笔尾整理形状，双指缩放查看细节。'],
      ['在资料上批注', '打开 PDF、照片、Word 与 PowerPoint，直接在页面上圈画和记笔记。'],
      ['边写边问', '把画板上的公式或图交给助教，再把解答带回画板。'],
    ],
    account: '把笔记留在浏览器，也可选择开启 Google Drive 同步。',
  },
  'zh-Hant': {
    headline: ['讓想法', '躍然紙上。'],
    intro: '為 Apple Pencil 設計的無限手寫畫板。寫筆記、批註文件，或把正在思考的問題交給畫布助教。',
    features: '產品介紹',
    signIn: '登入',
    try: '試寫一筆',
    demo: '試寫畫板',
    hint: '用筆、手指或滑鼠寫一筆。離開後清空試寫內容。',
    paperTitle: '一筆，新的想法',
    paperNote: '沿著曲線寫下你的批註',
    featureTitle: '從第一筆到下一步',
    cards: [
      ['手寫與繪圖', '隨手切換鉛筆與螢光筆。長按筆尾整理形狀，雙指縮放查看細節。'],
      ['在資料上批註', '開啟 PDF、照片、Word 與 PowerPoint，直接在頁面上圈畫和寫筆記。'],
      ['邊寫邊問', '把畫板上的公式或圖交給助教，再把解答帶回畫板。'],
    ],
    account: '把筆記留在瀏覽器，也可以選擇開啟 Google Drive 同步。',
  },
  en: {
    headline: ['Let ideas', 'take shape.'],
    intro: 'An infinite handwriting canvas for Apple Pencil. Take notes, mark up documents or ask the canvas tutor about what you’re working on.',
    features: 'Explore features',
    signIn: 'Sign in',
    try: 'Try a stroke',
    demo: 'Practice board',
    hint: 'Write with a pen, finger or mouse. Your practice marks clear when you leave.',
    paperTitle: 'An idea takes shape',
    paperNote: 'Try adding a note to the curve',
    featureTitle: 'From the first stroke',
    cards: [
      ['Write and draw', 'Switch between pencil and highlighter. Hold to tidy a shape and pinch to zoom in.'],
      ['Mark up documents', 'Open a PDF, photo, Word or PowerPoint file and write directly on the page.'],
      ['Ask as you write', 'Show the tutor a diagram or equation on your canvas, then bring its answer back onto the board.'],
    ],
    account: 'Keep notes in your browser and turn on Google Drive sync whenever you want.',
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
